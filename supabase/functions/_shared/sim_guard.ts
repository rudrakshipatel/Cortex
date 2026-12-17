// =============================================================================
// Curion — simulator request guards (shared by simulator-turn + simulator-voice)
//
//   • input-length limits                         → 400 input_too_long
//   • per-user per-minute / per-day + global caps → 429 rate_limited
//   • emergency kill switch                       → 503 feature_disabled
//   • in-case overdraft cap (zero-credit bypass)  → 402 insufficient_credits
//   • turns after the encounter ended             → 409 encounter_completed
//   • request_id de-duplication                   → 409 request_in_progress / replay
//
// Limits live in public.ai_limit_config (editable without a deploy).
//
// When the limit guard can't be checked (RPC error, timeout, function missing)
// AI requests are NOT let through unlimited: a per-instance in-memory budget
// (DEGRADED_LIMITS) bounds them, and beyond it they get a recoverable
// 503 temporarily_unavailable. Non-AI actions never touch the guard, so they
// keep working. Every degraded decision is logged.
// =============================================================================

import { degradedPolicy, emergencyStopActive, emergencyStopResponse } from "./spend_controls.ts";
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";
import { logEvent } from "./log.ts";

export const INPUT_LIMITS = {
  text: 1000,          // typed question to the patient
  mentor: 1000,        // question to Dr. Vix
  command: 500,        // free-text "order anything"
  speak: 600,          // text-to-speech of a line
  generic: 300,        // names / keys / system ids inside actions
  investigateMany: 12, // keys per investigate_many
  audioBase64: 4_000_000, // ≈ 3 MB of audio (well over 2 min of AAC)
  requestId: 64,
} as const;

/** Actions that never call a model: not rate-limited, never blocked for credits. */
export const NON_AI_ACTIONS = new Set([
  "monitor", "examine", "differential", "diagnose", "treat", "advance_time",
  "escalate", "refer", "transfer", "debrief_status",
]);
/** The only actions still accepted once an encounter has ended. */
export const AFTER_END_ACTIONS = new Set(["end", "complete_debrief", "debrief_status", "monitor"]);
/** Finishing a case is never blocked for credits (the overdraft cap is skipped). */
export const DEBRIEF_ACTIONS = new Set(["end", "complete_debrief"]);

export interface SimInput {
  text?: string; command?: string; audio_base64?: string; mime?: string; mentor?: boolean;
  action?: { type: string; [k: string]: unknown };
}

export const jsonResponse = (b: unknown, status = 200, headers: Record<string, string> = {}) =>
  new Response(JSON.stringify(b), { status, headers: { "Content-Type": "application/json", ...headers } });

export function errorResponse(status: number, error: string, message: string, extra: Record<string, unknown> = {}) {
  const headers: Record<string, string> = {};
  if (typeof extra.retry_after_seconds === "number") headers["Retry-After"] = String(extra.retry_after_seconds);
  return jsonResponse({ error, message, ...extra }, status, headers);
}

/** Returns an error Response when an input exceeds its limit, else null. */
export function checkInputLimits(input: SimInput, requestId?: unknown): Response | null {
  const tooLong = (field: string, max: number) =>
    errorResponse(400, "input_too_long", `That's too long — please keep it under ${max} characters.`, { field, max });
  if (requestId !== undefined && requestId !== null &&
      (typeof requestId !== "string" || requestId.length < 8 || requestId.length > INPUT_LIMITS.requestId)) {
    return errorResponse(400, "bad_request_id", "Invalid request id.");
  }
  if (typeof input.text === "string" && input.text.length > INPUT_LIMITS.text) return tooLong("text", INPUT_LIMITS.text);
  if (typeof input.command === "string" && input.command.length > INPUT_LIMITS.command) return tooLong("command", INPUT_LIMITS.command);
  if (typeof input.audio_base64 === "string" && input.audio_base64.length > INPUT_LIMITS.audioBase64) {
    return errorResponse(400, "input_too_long", "That recording is too long — please ask a shorter question.", { field: "audio", max: INPUT_LIMITS.audioBase64 });
  }
  const a = input.action;
  if (a) {
    if (typeof a.type !== "string" || a.type.length > 40) return errorResponse(400, "bad_action", "Unknown action.");
    for (const [k, v] of Object.entries(a)) {
      if (k === "type") continue;
      const max = k === "text" ? (a.type === "speak" ? INPUT_LIMITS.speak : INPUT_LIMITS.mentor)
        : k === "handover" || k === "note" ? INPUT_LIMITS.text : INPUT_LIMITS.generic;
      if (typeof v === "string" && v.length > max) return tooLong(`action.${k}`, max);
      if (k === "order" && v && typeof v === "object") {
        for (const [ok, ov] of Object.entries(v as Record<string, unknown>)) {
          if (typeof ov === "string" && ov.length > INPUT_LIMITS.command) return tooLong(`action.order.${ok}`, INPUT_LIMITS.command);
        }
      }
      if (Array.isArray(v)) {
        if (k === "keys" && v.length > INPUT_LIMITS.investigateMany) return tooLong("action.keys", INPUT_LIMITS.investigateMany);
        if (v.length > 50) return tooLong(`action.${k}`, 50);
        if (v.some((x) => typeof x === "string" && x.length > INPUT_LIMITS.generic)) return tooLong(`action.${k}`, INPUT_LIMITS.generic);
      }
    }
  }
  return null;
}

/** Does this request spend AI (and so count against the rate limits)? */
export function usesAi(input: SimInput): boolean {
  if (input.audio_base64 || typeof input.text === "string" || typeof input.command === "string") return true;
  const t = input.action?.type;
  return !!t && !NON_AI_ACTIONS.has(t);
}

export interface GuardResult { response: Response | null }

// ---- bounded fallback when the DB guard can't be checked ----------------------
// PER EDGE-FUNCTION INSTANCE (memory is per isolate). This is NOT a global spending
// cap: the worst case is (number of instances) × these numbers while the DB is
// unreachable. Global caps = the DB guard (when reachable) + provider-side limits.
// AI_DEGRADED_POLICY=closed disables this fallback (see spend_controls.ts).
export const DEGRADED_LIMITS = {
  perUserPerMinute: 12,      // ≈ a fast typed/voice conversation
  perInstancePerMinute: 120, // all users through one instance
  retryAfterSeconds: 15,
  rpcTimeoutMs: 3000,        // a hung guard RPC counts as unavailable
};
const degradedUser = new Map<string, number[]>();
let degradedAll: number[] = [];

/** Test hook. */
export function resetDegradedBudget() { degradedUser.clear(); degradedAll = []; }

/** Count one AI request against the in-memory budget; false = over budget. */
export function takeDegradedBudget(userId: string, now = Date.now()): boolean {
  const cutoff = now - 60_000;
  degradedAll = degradedAll.filter((t) => t > cutoff);
  const mine = (degradedUser.get(userId) ?? []).filter((t) => t > cutoff);
  if (mine.length >= DEGRADED_LIMITS.perUserPerMinute || degradedAll.length >= DEGRADED_LIMITS.perInstancePerMinute) {
    degradedUser.set(userId, mine);
    return false;
  }
  mine.push(now); degradedAll.push(now); degradedUser.set(userId, mine);
  if (degradedUser.size > 5000) {           // keep memory bounded
    for (const [k, v] of degradedUser) if (!v.some((t) => t > cutoff)) degradedUser.delete(k);
  }
  return true;
}

export const temporarilyUnavailable = (retry = DEGRADED_LIMITS.retryAfterSeconds) =>
  errorResponse(503, "temporarily_unavailable", "Curion is having a brief hiccup. Please try again in a moment.",
                { retry_after_seconds: retry });

// deno-lint-ignore no-explicit-any
type RpcResult = { data: any; error: { code?: string; message?: string } | null };

/** Run an RPC with a timeout; a timeout or a thrown error comes back as `error`. */
export async function rpcWithTimeout(service: SupabaseClient, fn: string, args: Record<string, unknown>,
                                     ms = DEGRADED_LIMITS.rpcTimeoutMs): Promise<RpcResult> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    const timeout = new Promise<RpcResult>((resolve) => {
      timer = setTimeout(() => resolve({ data: null, error: { code: "TIMEOUT", message: `${fn} timed out after ${ms} ms` } }), ms);
    });
    return await Promise.race([service.rpc(fn, args) as unknown as Promise<RpcResult>, timeout]);
  } catch (e) {
    return { data: null, error: { code: "EXCEPTION", message: String(e) } };
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

export const isMissingRpc = (e: { code?: string; message?: string } | null) =>
  !!e && (e.code === "PGRST202" || e.code === "42883" || /could not find the function/i.test(e.message ?? ""));

/** Emergency stop (env) → rate limits + kill switch + in-case overdraft (one DB round-trip). */
export async function runRequestGuard(
  service: SupabaseClient,
  o: { userId: string; encounterId: string; countAi: boolean; checkOverdraft: boolean; endpoint: string },
): Promise<Response | null> {
  if (!o.countAi && !o.checkOverdraft) return null;
  if (o.countAi && emergencyStopActive()) {
    logEvent("warn", "ai_emergency_stop_reject", { endpoint: o.endpoint, user_id: o.userId });
    return emergencyStopResponse("simulator");
  }
  const { data, error } = await rpcWithTimeout(service, "sim_request_guard", {
    p_user: o.userId, p_encounter: o.encounterId, p_count: o.countAi, p_check_overdraft: o.checkOverdraft,
  });
  if (error || !data) {
    // Limits can't be verified. Bounded fallback instead of fail-open.
    const reason = !error ? "empty" : isMissingRpc(error) ? "missing_function" : error.code === "TIMEOUT" ? "timeout" : "error";
    if (!o.countAi) {
      logEvent("warn", "sim_guard_unavailable", { endpoint: o.endpoint, reason, code: error?.code, msg: error?.message });
      return null;
    }
    if (degradedPolicy() === "closed") {
      logEvent("error", "sim_guard_degraded_closed", { endpoint: o.endpoint, user_id: o.userId, reason, code: error?.code });
      return temporarilyUnavailable();
    }
    const allowed = takeDegradedBudget(o.userId);
    logEvent(allowed ? "warn" : "error", allowed ? "sim_guard_degraded_allow" : "sim_guard_degraded_reject",
             { endpoint: o.endpoint, user_id: o.userId, encounter_id: o.encounterId, reason, code: error?.code, msg: error?.message });
    return allowed ? null : temporarilyUnavailable();
  }
  if (data?.allowed !== false) return null;
  const retry = Number(data.retry_after_seconds ?? 60);
  logEvent("warn", "sim_guard_blocked", { endpoint: o.endpoint, user_id: o.userId, encounter_id: o.encounterId,
                                          error: data.error, scope: data.scope });
  switch (data.error) {
    case "insufficient_credits":
      return errorResponse(402, "insufficient_credits", "You're out of Credits. Top up to keep going.");
    case "feature_disabled":
      return errorResponse(503, "feature_disabled", "The simulator is paused for a moment. Please try again later.",
                           { feature: "simulator", retry_after_seconds: retry });
    default:
      return errorResponse(429, "rate_limited",
        data.scope === "day" ? "You've reached today's simulator limit. Please come back tomorrow."
          : data.scope === "global" ? "Curion is very busy right now. Please try again shortly."
          : "You're going a bit fast — please wait a moment and try again.",
        { scope: data.scope, retry_after_seconds: retry });
  }
}

// ---- request_id de-duplication ---------------------------------------------

export type ClaimState = "new" | "processing" | "done" | "forbidden" | "unavailable";

export async function claimRequest(service: SupabaseClient, encounterId: string, requestId: string, userId: string)
  : Promise<{ state: ClaimState; response?: Record<string, unknown> }> {
  const { data, error } = await rpcWithTimeout(service, "sim_request_claim",
    { p_encounter: encounterId, p_request: requestId, p_user: userId });
  if (error) {
    logEvent("warn", "sim_request_claim_unavailable", { code: error.code, msg: error.message });
    return { state: "unavailable" };
  }
  return { state: data?.state ?? "unavailable", response: data?.response ?? undefined };
}

export async function finishRequest(service: SupabaseClient, encounterId: string, requestId: string,
                                    ok: boolean, response?: Record<string, unknown>): Promise<void> {
  const { error } = await service.rpc("sim_request_finish",
    { p_encounter: encounterId, p_request: requestId, p_ok: ok, p_response: ok ? response ?? null : null });
  if (error) logEvent("error", "sim_request_finish_failed", { encounter_id: encounterId, request_id: requestId, msg: error.message });
}

/** The stored replay omits bulky audio (a replay is a recovery path, not a re-play). */
export function replayable(body: Record<string, unknown>): Record<string, unknown> {
  const { audio: _audio, timings: _t, ...rest } = body as Record<string, unknown> & { audio?: unknown; timings?: unknown };
  return rest;
}

export const requestInProgress = () =>
  errorResponse(409, "request_in_progress", "Still working on your last request…");
export const stateConflict = () =>
  errorResponse(409, "state_conflict", "Something else updated this case at the same moment. Please try again.");
export const encounterCompleted = () =>
  errorResponse(409, "encounter_completed", "This case has ended. Open the debrief to see how you did.");
