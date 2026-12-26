// Curion — AMC exam mode: loading stations / attempts (service role, ownership checked).
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";
import { rpcWithTimeout } from "../sim_guard.ts";
import { logEvent } from "../log.ts";
import type { AttemptLine, Station } from "./types.ts";
import type { GateResult } from "../credits.ts";

export async function loadStation(service: SupabaseClient, id: string): Promise<Station | null> {
  const { data, error } = await service.from("amc_stations").select("*").eq("id", id).maybeSingle();
  if (error || !data) return null;
  return data as Station;
}

export interface Attempt {
  id: string; user_id: string; station_id: string; status: string;
  started_at: string; ended_at: string | null; result: Record<string, unknown> | null;
  global_rating: number | null; passed: boolean | null;
}

/** The caller's own attempt (null when missing or someone else's). */
export async function loadOwnAttempt(service: SupabaseClient, id: string, userId: string): Promise<Attempt | null> {
  const { data } = await service.from("amc_attempts").select("*").eq("id", id).eq("user_id", userId).maybeSingle();
  return (data as Attempt) ?? null;
}

export async function loadLines(service: SupabaseClient, attemptId: string): Promise<AttemptLine[]> {
  const { data } = await service.from("amc_attempt_lines")
    .select("task_index, speaker, text, at_second, typed").eq("attempt_id", attemptId).order("id");
  return (data ?? []) as AttemptLine[];
}

export async function addLines(service: SupabaseClient, attemptId: string, lines: AttemptLine[]): Promise<void> {
  if (!lines.length) return;
  const { error } = await service.from("amc_attempt_lines").insert(lines.map((l) => ({ ...l, attempt_id: attemptId })));
  if (error) logEvent("error", "amc_lines_insert_failed", { attempt_id: attemptId, msg: error.message });
}

/** Same rules as creditGate(), keyed on AMC stations. */
/** Exam mode is Pro only, except a free player inside their one free station
 *  (`free`: allowed, never charged, typing only). `proRequired` → refuse with a Pro message; else the
 *  same credit rules as the simulator. Degraded (RPC down) → allowed and charged:
 *  starting an attempt already required Pro. */
export type AmcGate = GateResult & { proRequired?: boolean; free?: boolean };

export async function amcCreditGate(service: SupabaseClient, userId: string, stationId: string): Promise<AmcGate> {
  const { data, error } = await rpcWithTimeout(service, "amc_credits_gate", { p_user: userId, p_station: stationId });
  if (error || !data) {
    logEvent("warn", "amc_credits_gate_unavailable", { user_id: userId, code: error?.code, msg: error?.message });
    return { allowed: true, charge: true, isPro: false, balance: 0, degraded: true };
  }
  return { allowed: !!data.allowed, charge: data.charge !== false, isPro: !!data.is_pro,
           balance: Number(data.balance ?? 0), inCase: !!data.in_case, proRequired: !!data.pro_required,
           free: !!data.free };
}

/** The refusal sent when a non-Pro user reaches an exam-mode endpoint. */
export function proRequiredResponse(): Response {
  return new Response(JSON.stringify({ error: "pro_required", message: "AMC exam mode is part of Curion Pro." }),
    { status: 403, headers: { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*" } });
}

/** Dr. Vix is an older man, so he always speaks with a man's voice: ElevenLabs
 *  "Bill" (older, wise). Not in the patients' pools, so he never sounds like one. */
export const DR_VIX_VOICE = "pqHfZKP75CvOlQylNhV4";

/** The examiner's (Dr. Vix's) voice: AMC_EXAMINER_VOICE if set, else his own.
 *  Never the router's default, which is a woman's voice. */
export function examinerVoice(env: (k: string) => string | undefined, provider = "elevenlabs"): string | undefined {
  return env("AMC_EXAMINER_VOICE") || (provider === "elevenlabs" ? DR_VIX_VOICE : undefined);
}
