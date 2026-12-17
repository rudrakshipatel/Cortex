// Spend controls that do NOT depend on the database.
//
// Layers of AI spend protection, from strongest to weakest (see SPEND_ALERTS.md):
//   1. Provider-side hard limits (Gemini quota, OpenAI project budget, ElevenLabs plan/overage cap)
//      — the only true global caps; configured in each provider's console.
//   2. AI_EMERGENCY_STOP secret (this file) — refuses every user-facing AI request before any DB
//      or provider call. Works when the database is down.
//   3. DB limits (sim_request_guard / increment_ai_usage): per-user minute/day, global per-day,
//      ai_kill_switch. Shared by all instances, so these ARE global — while the DB is reachable.
//   4. Degraded fallback (sim_guard.ts takeDegradedBudget): used only when (3) can't be checked.
//      It is PER INSTANCE (in-memory), NOT a global cap: worst case = instances × limits.
//      AI_DEGRADED_POLICY=closed turns it off (fail closed: 503 while the DB guard is unavailable).

const TRUE = new Set(["1", "true", "on", "yes"]);

function env(name: string): string | undefined {
  try { return Deno.env.get(name) ?? undefined; } catch { return undefined; }   // no env permission → unset
}

/** AI_EMERGENCY_STOP=1 → refuse all user-facing AI requests. Read per request. */
export function emergencyStopActive(read: (n: string) => string | undefined = env): boolean {
  return TRUE.has((read("AI_EMERGENCY_STOP") ?? "").trim().toLowerCase());
}

export type DegradedPolicy = "bounded" | "closed";
/** AI_DEGRADED_POLICY=closed → no AI while the DB guard is unavailable; anything else → bounded. */
export function degradedPolicy(read: (n: string) => string | undefined = env): DegradedPolicy {
  return (read("AI_DEGRADED_POLICY") ?? "").trim().toLowerCase() === "closed" ? "closed" : "bounded";
}

export function emergencyStopResponse(feature: string): Response {
  return new Response(JSON.stringify({
    error: "feature_disabled",
    message: "This feature is paused for a moment. Please try again later.",
    feature, retry_after_seconds: 300,
  }), { status: 503, headers: { "Content-Type": "application/json", "Retry-After": "300" } });
}
