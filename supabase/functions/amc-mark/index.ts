// =============================================================================
// Curion — AMC station marking (exam mode).
//
// POST { attempt_id }
//   Ends the attempt and marks it AMC-style from the server-recorded transcript
//   (the client's copy is never trusted): key steps, the station's domains
//   (0–7), and a global rating 1–7 that alone decides PASS (≥ 4) / FAIL.
//   Marked twice in parallel at low temperature with a strong model; if the two
//   global ratings differ by more than 1, a third pass runs and the middle one
//   is used (see _shared/amc/marking.ts for the hard rules applied to each pass).
//   Idempotent: a finished attempt returns its stored result; one still being
//   marked returns { pending: true } (call again in a few seconds).
// Returns { result, global_rating, passed, curion_average, pass_mark }
//
// The app also sends `telemetry` (its exam-clock timings: when the candidate
// spoke / typed, when replies played, how each part ended). It never affects
// the marks; it's analysed in code (_shared/amc/timing.ts) and stored as
// result.timing for the Time Management & Fluency debrief.
//
// POST { attempt_id, action: "debrief" }
//   The detailed debrief (Where you lost points, time & fluency, Australian
//   clinical practice) for a marked attempt: ONE extra model call that explains
//   the final marks (never re-marks), checked in code (_shared/amc/debrief.ts),
//   stored as result.debrief. Idempotent; { pending: true } while it's written.
//   Not charged unless AMC_DEBRIEF_CHARGE=1.
//
// Model (marking and debrief): AMC_MARK_MODEL (default gemini-2.5-flash, as in the simulator's
// debrief; since 1 Dec 2026 Google answers that name with gemini-3.5-flash-lite, same price),
// falling back to AMC_MARK_FALLBACK_MODEL (default gemini-3.8-flash); thinking AMC_MARK_THINKING (default 4096).
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { buildRouter, serviceClient, type ModelCallLog } from "../_shared/simulator/index.ts";
import { chargeCredits } from "../_shared/credits.ts";
import { jsonResponse } from "../_shared/sim_guard.ts";
import { logEvent, errText } from "../_shared/log.ts";
import { amcCreditGate, loadLines, loadOwnAttempt, loadStation } from "../_shared/amc/store.ts";
import { MARKING_SYSTEM, markingUser } from "../_shared/amc/prompts.ts";
import {
  applyHardRules, choosePass, needsThirdPass, normalisePass, passed, PASS_MARK, timeUsedPerTask, type MarkPass,
} from "../_shared/amc/marking.ts";
import { DOMAINS, type Station } from "../_shared/amc/types.ts";
import { readableJson } from "../_shared/amc/readable.ts";
import { analyseTiming, sanitiseTelemetry, type TimingAnalysis } from "../_shared/amc/timing.ts";
import { DEBRIEF_SYSTEM, debriefUser, normaliseDebrief } from "../_shared/amc/debrief.ts";

const json = (b: unknown, s = 200) => jsonResponse(b, s);

async function curionAverage(service: ReturnType<typeof serviceClient>, stationId: string) {
  const { data } = await service.from("amc_attempts").select("global_rating")
    .eq("station_id", stationId).eq("status", "completed").not("global_rating", "is", null).limit(2000);
  const xs = (data ?? []).map((r) => Number(r.global_rating)).filter((n) => n > 0);
  return xs.length ? Math.round((xs.reduce((a, b) => a + b, 0) / xs.length) * 10) / 10 : null;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await anon.auth.getUser(token);
  if (!userData?.user) return json({ error: "Please sign in." }, 401);
  const userId = userData.user.id;

  let body: { attempt_id?: string; action?: string; telemetry?: unknown };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  if (!body.attempt_id) return json({ error: "missing attempt_id" }, 400);

  const service = serviceClient();
  let attempt = await loadOwnAttempt(service, body.attempt_id, userId);
  if (!attempt) return json({ error: "attempt not found" }, 404);
  const station = await loadStation(service, attempt.station_id);
  if (!station) return json({ error: "station not found" }, 404);

  if (body.action === "debrief") return await debrief(service, attempt, station, userId);

  const done = async () => json({
    result: attempt!.result, global_rating: attempt!.global_rating, passed: attempt!.passed,
    curion_average: await curionAverage(service, station.id), pass_mark: PASS_MARK,
  });
  if (attempt.status === "completed" && attempt.result) return done();

  // Claim the marking (single flight). A stale claim (> 3 min) can be retaken.
  const now = new Date();
  const staleBefore = new Date(now.getTime() - 180_000).toISOString();
  const { data: claimed } = await service.from("amc_attempts")
    .update({ status: "marking", ended_at: now.toISOString(), mark_error: null })
    .eq("id", attempt.id).eq("user_id", userId)
    .or(`status.eq.active,status.eq.failed,and(status.eq.marking,ended_at.lt."${staleBefore}")`)
    .select("id");
  if (!claimed?.length) {
    attempt = await loadOwnAttempt(service, attempt.id, userId);
    if (attempt?.status === "completed" && attempt.result) return done();
    return json({ pending: true });
  }

  const lines = await loadLines(service, attempt.id);
  const timeUsed = timeUsedPerTask(lines, station.tasks.length);
  const telemetry = sanitiseTelemetry(body.telemetry, station.tasks);
  let timing: TimingAnalysis | null = null;
  try { timing = analyseTiming(telemetry, station.tasks, lines); }
  catch (e) { logEvent("warn", "amc_timing_failed", { attempt_id: attempt.id, msg: errText(e) }); }
  const stationDomains = (((station.marking ?? {}) as Record<string, unknown>).domains as { key: string; name?: string }[] | undefined)
    ?.filter((d) => d && typeof d.key === "string") ?? [];

  const modelCalls: ModelCallLog[] = [];
  const router = buildRouter(Deno.env.get, (log) => modelCalls.push(log));
  const spec = router.spec("evaluation");
  spec.provider = "gemini";
  spec.model = Deno.env.get("AMC_MARK_MODEL") ?? "gemini-2.5-flash";
  spec.temperature = 0.1;
  const thinking = Number(Deno.env.get("AMC_MARK_THINKING") ?? "4096");
  spec.thinkingBudget = Number.isFinite(thinking) ? thinking : 4096;
  spec.maxTokens = 32768;
  // A model Google retires (or a transient failure) falls back to the bigger model.
  spec.fallback = { ...spec, model: Deno.env.get("AMC_MARK_FALLBACK_MODEL") ?? "gemini-3.8-flash", fallback: undefined };

  const user = markingUser(station, lines, timeUsed);
  const markOnce = async (): Promise<MarkPass> => {
    const raw = await readableJson(() => router.run("evaluation", {
      system: MARKING_SYSTEM, messages: [{ role: "user", content: user }], json: true, timeoutMs: 110_000, maxAttempts: 2,
    }), (n, length) => logEvent("warn", "amc_mark_unreadable", { attempt_id: attempt!.id, n, length }));
    return applyHardRules(normalisePass(raw, stationDomains), station.main_focus);
  };

  try {
    const settled = await Promise.allSettled([markOnce(), markOnce()]);
    const passes = settled.filter((s): s is PromiseFulfilledResult<MarkPass> => s.status === "fulfilled").map((s) => s.value);
    for (const s of settled) if (s.status === "rejected") logEvent("warn", "amc_mark_round_lost", { attempt_id: attempt.id, msg: errText(s.reason) });
    if (!passes.length) throw (settled[0] as PromiseRejectedResult).reason;
    if (passes.length === 2 && needsThirdPass(passes[0], passes[1])) {
      try { passes.push(await markOnce()); } catch (e) { logEvent("warn", "amc_mark_third_failed", { attempt_id: attempt.id, msg: errText(e) }); }
    }
    const final = choosePass(passes);
    const result = {
      ...final,
      station: { title: station.title, main_focus: station.main_focus, discipline: station.discipline },
      tasks: station.tasks.map((t, i) => ({ label: t.label, seconds: t.seconds, seconds_with_speech: timeUsed[i] ?? 0 })),
      passes: passes.map((p) => p.global_rating),
      ...(telemetry ? { telemetry } : {}),
      ...(timing ? { timing } : {}),
      domain_names: DOMAINS,
      marked_at: new Date().toISOString(),
    };
    const ok = passed(final);
    await service.from("amc_attempts").update({
      status: "completed", result, global_rating: final.global_rating, passed: ok,
    }).eq("id", attempt.id);

    const gate = await amcCreditGate(service, userId, station.id);
    if (gate.charge) await chargeCredits(service, userId, "amc_mark", { calls: modelCalls }, `${attempt.id}:mark`);

    attempt = { ...attempt, status: "completed", result, global_rating: final.global_rating, passed: ok };
    logEvent("info", "amc_marked", { attempt_id: attempt.id, station_id: station.id, global: final.global_rating, passes: result.passes });
    return done();
  } catch (e) {
    logEvent("error", "amc_mark_failed", { attempt_id: attempt.id, msg: errText(e) });
    await service.from("amc_attempts").update({ status: "failed", mark_error: errText(e).slice(0, 500) }).eq("id", attempt.id);
    return json({ error: "Marking didn't finish. Please try again." }, 502);
  }
});

// ---- The detailed debrief (action: "debrief") -----------------------------------

const DEBRIEF_STALE_MS = 180_000;

async function guidelineTitles(service: ReturnType<typeof serviceClient>, station: Station): Promise<string[]> {
  const ids = ((station as unknown as { sources?: { guideline_ids?: unknown } }).sources?.guideline_ids);
  if (!Array.isArray(ids) || !ids.length) return [];
  const { data } = await service.from("amc_guidelines").select("title").in("id", ids.filter((x) => typeof x === "string"));
  return (data ?? []).map((g) => String(g.title)).filter(Boolean);
}

async function debrief(
  service: ReturnType<typeof serviceClient>,
  attempt: NonNullable<Awaited<ReturnType<typeof loadOwnAttempt>>>,
  station: Station,
  userId: string,
): Promise<Response> {
  if (attempt.status !== "completed" || !attempt.result) return json({ error: "not marked yet" }, 409);
  const result = attempt.result as Record<string, unknown>;
  const existing = result.debrief as { status?: string; started_at?: string } | undefined;
  if (existing?.status === "ready") return json({ debrief: existing, timing: result.timing ?? null });
  const fresh = existing?.status === "pending" && existing.started_at
    && Date.now() - Date.parse(existing.started_at) < DEBRIEF_STALE_MS;
  if (fresh) return json({ pending: true });

  // Claim it (single flight): only if the stored result still has the same debrief state.
  const startedAt = new Date().toISOString();
  let claim = service.from("amc_attempts")
    .update({ result: { ...result, debrief: { status: "pending", started_at: startedAt } } })
    .eq("id", attempt.id).eq("user_id", userId);
  claim = existing?.started_at
    ? claim.eq("result->debrief->>started_at", existing.started_at)
    : existing ? claim.eq("result->debrief->>status", String(existing.status)) : claim.is("result->debrief", null);
  const { data: claimed } = await claim.select("id");
  if (!claimed?.length) return json({ pending: true });

  const lines = await loadLines(service, attempt.id);
  // Older attempts were marked before timing existed: analyse what we have (it
  // says plainly that detailed timing wasn't recorded).
  const timing = (result.timing as TimingAnalysis | undefined) ?? analyseTiming(null, station.tasks, lines);
  const final = {
    key_steps: (result.key_steps ?? []) as never, domains: (result.domains ?? []) as never,
    mistakes: (result.mistakes ?? []) as never, unsafe: (result.unsafe ?? { flag: false, reason: "" }) as never,
    global_rating: Number(result.global_rating ?? attempt.global_rating ?? 0), global_reason: String(result.global_reason ?? ""),
    ideal_answer: [], summary: "",
  };
  const guidelines = await guidelineTitles(service, station);

  const modelCalls: ModelCallLog[] = [];
  const router = buildRouter(Deno.env.get, (log) => modelCalls.push(log));
  const spec = router.spec("evaluation");
  spec.provider = "gemini";
  spec.model = Deno.env.get("AMC_DEBRIEF_MODEL") ?? Deno.env.get("AMC_MARK_MODEL") ?? "gemini-2.5-flash";
  spec.temperature = 0.2;
  const thinking = Number(Deno.env.get("AMC_DEBRIEF_THINKING") ?? "2048");
  spec.thinkingBudget = Number.isFinite(thinking) ? thinking : 2048;
  spec.maxTokens = 16384;
  spec.fallback = { ...spec, model: Deno.env.get("AMC_MARK_FALLBACK_MODEL") ?? "gemini-3.8-flash", fallback: undefined };

  try {
    const raw = await readableJson(() => router.run("evaluation", {
      system: DEBRIEF_SYSTEM,
      messages: [{ role: "user", content: debriefUser(station, lines, final, timing, guidelines) }],
      json: true, timeoutMs: 110_000, maxAttempts: 2,
    }), (n, length) => logEvent("warn", "amc_debrief_unreadable", { attempt_id: attempt.id, n, length }));
    const d = normaliseDebrief(raw, final, lines, guidelines);
    const stored = { status: "ready", ...d, generated_at: new Date().toISOString() };
    // Re-read so nothing else in the result is overwritten.
    const latest = await loadOwnAttempt(service, attempt.id, userId);
    await service.from("amc_attempts")
      .update({ result: { ...(latest?.result ?? result), timing, debrief: stored } }).eq("id", attempt.id);
    if (Deno.env.get("AMC_DEBRIEF_CHARGE") === "1") {
      const gate = await amcCreditGate(service, userId, station.id);
      if (gate.charge) await chargeCredits(service, userId, "amc_mark", { calls: modelCalls }, `${attempt.id}:debrief`);
    }
    logEvent("info", "amc_debrief_ready", { attempt_id: attempt.id, lost: d.lost_points.length,
      practice: d.australian_practice.length, measured: timing.measured });
    return json({ debrief: stored, timing });
  } catch (e) {
    logEvent("error", "amc_debrief_failed", { attempt_id: attempt.id, msg: errText(e) });
    const latest = await loadOwnAttempt(service, attempt.id, userId);
    await service.from("amc_attempts").update({ result: { ...(latest?.result ?? result),
      debrief: { status: "failed", started_at: startedAt, error: errText(e).slice(0, 300) } } }).eq("id", attempt.id);
    return json({ error: "The detailed debrief didn't finish. Please try again." }, 502);
  }
}
