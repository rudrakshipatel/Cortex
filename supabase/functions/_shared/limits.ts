// =============================================================================
// Curion — abuse limits shared by the AI edge functions (security audit 2026-12-09)
//
// While AI credits are switched off nothing else bounds how much AI a single
// account can use, so the functions that are NOT tied to a running simulator
// turn (ask-ai, simulator-image, elevenlabs-stt-token) get:
//   • a per-user daily cap (public.ai_usage via increment_ai_usage, service role)
//   • for the simulator helpers: the caller must have a simulator encounter
//     that started in the last 24 hours (i.e. they are actually playing a case;
//     after the sim_start_encounter Pro gate that means Pro or the free case).
// hasRecentEncounter fails open on a database error (the daily cap still bounds use).
// The daily cap does NOT fail open any more (final pass 2026-12-17): if it can't be
// counted (error / timeout / missing RPC) the call is served from the same bounded
// per-instance budget as the simulator guard, then refused with a recoverable 503.
// =============================================================================

import { degradedPolicy, emergencyStopActive, emergencyStopResponse } from "./spend_controls.ts";
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";
import { rpcWithTimeout, takeDegradedBudget, temporarilyUnavailable } from "./sim_guard.ts";
import { logEvent } from "./log.ts";

/** Generous: a heavy real user stays far below this. Override with AI_DAILY_CAP. */
export const DAILY_CAP = Number(Deno.env.get("AI_DAILY_CAP") ?? "200");

export const tooMany = () =>
  new Response(JSON.stringify({
    error: "rate_limited",
    message: "You've reached today's limit for this feature. Please try again tomorrow.",
  }), { status: 429, headers: { "Content-Type": "application/json" } });

/** Count one AI call for today. Returns the response to send when the call must
 *  be refused (429 over the cap, 503 when the cap can't be checked and the bounded
 *  fallback budget is used up), or null to proceed. */
export async function dailyCap(service: SupabaseClient, userId: string, feature: string): Promise<Response | null> {
  if (emergencyStopActive()) {
    logEvent("warn", "ai_emergency_stop_reject", { feature, user_id: userId });
    return emergencyStopResponse(feature);
  }
  const { data, error } = await rpcWithTimeout(service, "increment_ai_usage", { p_uid: userId });
  if (error) {
    if (degradedPolicy() === "closed") {
      logEvent("error", "ai_cap_degraded_closed", { feature, user_id: userId, code: error.code });
      return temporarilyUnavailable();
    }
    const allowed = takeDegradedBudget(`aux:${userId}`);
    logEvent(allowed ? "warn" : "error", allowed ? "ai_cap_degraded_allow" : "ai_cap_degraded_reject",
             { feature, user_id: userId, code: error.code, msg: error.message });
    return allowed ? null : temporarilyUnavailable();
  }
  return Number(data ?? 0) > DAILY_CAP ? tooMany() : null;
}

/** @deprecated use dailyCap (kept for any caller not yet migrated). */
export async function overDailyCap(service: SupabaseClient, userId: string): Promise<boolean> {
  return (await dailyCap(service, userId, "legacy")) !== null;
}

/** True when the user started a simulator encounter in the last 24 hours. */
export async function hasRecentEncounter(service: SupabaseClient, userId: string): Promise<boolean> {
  const since = new Date(Date.now() - 24 * 3600_000).toISOString();
  const { count, error } = await service.from("simulator_encounters")
    .select("id", { count: "exact", head: true })
    .eq("user_id", userId).gte("started_at", since);
  if (error) { console.error("hasRecentEncounter", error.message); return true; }
  return (count ?? 0) > 0;
}

/** True when the user started an AMC exam-mode station attempt in the last 24 hours. */
export async function hasRecentAmcAttempt(service: SupabaseClient, userId: string): Promise<boolean> {
  const since = new Date(Date.now() - 24 * 3600_000).toISOString();
  const { count, error } = await service.from("amc_attempts")
    .select("id", { count: "exact", head: true })
    .eq("user_id", userId).gte("started_at", since);
  if (error) { console.error("hasRecentAmcAttempt", error.message); return true; }
  return (count ?? 0) > 0;
}
