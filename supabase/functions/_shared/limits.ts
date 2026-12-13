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
// Both checks FAIL OPEN on a database error so an outage never blocks players.
// =============================================================================

import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

/** Generous: a heavy real user stays far below this. Override with AI_DAILY_CAP. */
export const DAILY_CAP = Number(Deno.env.get("AI_DAILY_CAP") ?? "200");

export const tooMany = () =>
  new Response(JSON.stringify({
    error: "rate_limited",
    message: "You've reached today's limit for this feature. Please try again tomorrow.",
  }), { status: 429, headers: { "Content-Type": "application/json" } });

/** Count one AI call for today; true when the user is over the cap. */
export async function overDailyCap(service: SupabaseClient, userId: string): Promise<boolean> {
  const { data, error } = await service.rpc("increment_ai_usage", { p_uid: userId });
  if (error) { console.error("increment_ai_usage", error.message); return false; }
  return Number(data ?? 0) > DAILY_CAP;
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
