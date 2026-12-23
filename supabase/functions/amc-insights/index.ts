// =============================================================================
// Curion — AMC Insights: the personalised learning plan (exam mode).
//
// POST { action: "get" }
//   The saved plan (instant, no AI): { plan, status, current, marked }.
//   `current` = it was built from the player's latest marked stations.
// POST { action: "build" }
//   Rebuilds the plan if a new station has been marked since (ONE model call
//   over the player's latest marked stations, checked in code —
//   _shared/amc/insights.ts), saves it in public.amc_insights and charges the
//   real AI cost in credits. Already current → returned without a model call or
//   a charge. Another build running → { pending: true } (call again shortly).
//
// Gate: Pro (or admin); credits on → needs a positive balance (402
// insufficient_credits); per-user daily AI cap. Reads only the caller's own
// attempts. Time management is deliberately not part of Insights.
//
// Model: AMC_INSIGHTS_MODEL (default: AMC_MARK_MODEL or gemini-3.8-flash),
// fallback AMC_MARK_FALLBACK_MODEL (default gemini-2.5-flash).
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { buildRouter, serviceClient, type ModelCallLog } from "../_shared/simulator/index.ts";
import { chargeCredits, creditGate, insufficientCredits } from "../_shared/credits.ts";
import { dailyCap } from "../_shared/limits.ts";
import { jsonResponse } from "../_shared/sim_guard.ts";
import { errText, logEvent } from "../_shared/log.ts";
import { proRequiredResponse } from "../_shared/amc/store.ts";
import {
  basisOf, buildEvidence, INSIGHTS_SYSTEM, insightsUser, MAX_ATTEMPTS, markedNewestFirst, normalisePlan,
  type MarkedAttempt,
} from "../_shared/amc/insights.ts";

const json = (b: unknown, s = 200) => jsonResponse(b, s);
/** A build older than this is treated as dead and may be claimed again. */
const STALE_MS = 3 * 60_000;

interface Row {
  user_id: string; basis: string; status: string; plan: unknown;
  started_at: string | null; generated_at: string | null; updated_at: string;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await anon.auth.getUser(token);
  if (!userData?.user) return json({ error: "Please sign in." }, 401);
  const userId = userData.user.id;

  let body: { action?: string };
  try { body = await req.json(); } catch { body = {}; }
  const action = body.action === "build" ? "build" : "get";

  const service = serviceClient();
  const { data: rows } = await service.from("amc_attempts")
    .select("id, started_at, ended_at, global_rating, result")
    .eq("user_id", userId).eq("status", "completed").not("global_rating", "is", null)
    .order("ended_at", { ascending: false, nullsFirst: false }).limit(MAX_ATTEMPTS + 10);
  const attempts = markedNewestFirst((rows ?? []) as MarkedAttempt[]);
  const basis = await basisOf(attempts);

  const { data: rowData } = await service.from("amc_insights").select("*").eq("user_id", userId).maybeSingle();
  const row = rowData as Row | null;
  const current = !!row && row.status === "ready" && row.basis === basis;
  const building = !!row && row.status === "pending" && !!row.started_at && Date.now() - Date.parse(row.started_at) < STALE_MS;

  if (action === "get") {
    return json({ plan: row?.plan ?? null, status: row?.status ?? "empty", current, pending: building, marked: attempts.length });
  }

  // ---- build ----
  if (!attempts.length) return json({ error: "no_marked_stations", message: "Finish an AMC station first." }, 400);
  if (current) return json({ plan: row!.plan, status: "ready", current: true, marked: attempts.length });
  if (building) return json({ pending: true });

  const [{ data: pro }, { data: admin }] = await Promise.all([
    service.rpc("is_pro", { p_uid: userId }),
    service.from("admins").select("id").eq("id", userId).maybeSingle(),
  ]);
  const isAdmin = !!admin;
  if (pro !== true && !isAdmin) return proRequiredResponse();
  const gate = await creditGate(service, userId);
  if (!gate.allowed && !isAdmin) return insufficientCredits();
  const capped = await dailyCap(service, userId, "amc-insights");
  if (capped) return capped;

  // Claim the build (one at a time per player).
  const startedAt = new Date().toISOString();
  const claim = { status: "pending", started_at: startedAt, updated_at: startedAt };
  if (!row) {
    const { error } = await service.from("amc_insights").insert({ user_id: userId, basis: "", ...claim });
    if (error) return json({ pending: true });
  } else {
    const { data: claimed } = await service.from("amc_insights").update(claim)
      .eq("user_id", userId).eq("updated_at", row.updated_at).select("user_id");
    if (!claimed?.length) return json({ pending: true });
  }

  const evidence = buildEvidence(attempts);
  const modelCalls: ModelCallLog[] = [];
  const router = buildRouter(Deno.env.get, (log) => modelCalls.push(log));
  const spec = router.spec("evaluation");
  spec.provider = "gemini";
  spec.model = Deno.env.get("AMC_INSIGHTS_MODEL") ?? Deno.env.get("AMC_MARK_MODEL") ?? "gemini-3.8-flash";
  spec.temperature = 0.2;
  const thinking = Number(Deno.env.get("AMC_INSIGHTS_THINKING") ?? "2048");
  spec.thinkingBudget = Number.isFinite(thinking) ? thinking : 2048;
  spec.maxTokens = 16384;
  spec.fallback = { ...spec, model: Deno.env.get("AMC_MARK_FALLBACK_MODEL") ?? "gemini-2.5-flash", fallback: undefined };

  try {
    const r = await router.run("evaluation", {
      system: INSIGHTS_SYSTEM,
      messages: [{ role: "user", content: insightsUser(evidence) }],
      json: true, timeoutMs: 110_000, maxAttempts: 2,
    });
    const raw = (r.json ?? JSON.parse(r.text)) as Record<string, unknown>;
    const plan = { ...normalisePlan(raw, evidence), generated_at: new Date().toISOString() };
    const now = new Date().toISOString();
    await service.from("amc_insights").update({
      basis, status: "ready", plan, generated_at: now, error: null, updated_at: now,
    }).eq("user_id", userId);
    if (gate.charge && !isAdmin) {
      await chargeCredits(service, userId, "amc_insights", { calls: modelCalls }, `amc-insights:${userId}:${basis}`);
    }
    logEvent("info", "amc_insights_ready", { user_id: userId, attempts: attempts.length, domains: plan.domains.length });
    return json({ plan, status: "ready", current: true, marked: attempts.length });
  } catch (e) {
    logEvent("error", "amc_insights_failed", { user_id: userId, msg: errText(e) });
    const now = new Date().toISOString();
    // Keep the last good plan; only the status says this build failed.
    await service.from("amc_insights").update({ status: row?.plan ? "ready" : "failed", error: errText(e).slice(0, 300),
      basis: row?.plan ? row.basis : "", updated_at: now }).eq("user_id", userId);
    return json({ error: "build_failed", message: "Your learning plan didn't update. Please try again." }, 502);
  }
});
