// Debrief control flow for simulator-turn (Phase 2 · items 5 + 8):
//   • idempotent: a claim in public.simulator_encounters decides who generates it;
//     repeats return the stored report, never re-run the AI or re-save performance;
//   • optional background generation (debrief_mode "async") + debrief_status polling;
//   • a failure is recorded (status 'failed') and can be retried; a failed attempt to
//     finish a partial debrief keeps the partial report.
// Unit-tested in debrief_test.ts.

import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";
import type { Orchestrator, ModelCallLog, FinalReport } from "../_shared/simulator/index.ts";
import { chargeCredits, isMissingFunction } from "../_shared/credits.ts";
import { requestInProgress, jsonResponse } from "../_shared/sim_guard.ts";
import { logEvent, errText } from "../_shared/log.ts";

const json = (b: unknown, s = 200) => jsonResponse(b, s);

// Supabase Edge Runtime: keep a task running after the response is sent.
declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void } | undefined;
export const runInBackground = (p: Promise<unknown>) => {
  if (typeof EdgeRuntime !== "undefined" && EdgeRuntime?.waitUntil) EdgeRuntime.waitUntil(p);
  else p.catch(() => {});   // local / tests: just let it run
};

/** Test hook: how long a synchronous (old-app) request waits for a debrief that
 *  another request is generating. */
export const debriefWait = { totalMs: 50_000, pollMs: 1500 };

type EncRow = Record<string, unknown> & { debrief_status?: string | null; debrief_report?: unknown; status?: string };

function debriefStatusOf(enc: EncRow): string {
  if (enc.debrief_status) return String(enc.debrief_status);
  return enc.status === "completed" ? "complete" : "none";   // legacy rows ended before this change
}

export async function debriefStatus(service: SupabaseClient, encounterId: string, enc: EncRow): Promise<Response> {
  // Re-read with the service role so the freshest status is returned.
  const { data } = await service.from("simulator_encounters").select("*").eq("id", encounterId).maybeSingle();
  const row = (data ?? enc) as EncRow;
  const status = debriefStatusOf(row);
  return json({ ok: true, response: {
    intent: "end_case", phase: "ended", debrief_status: status,
    report: status === "complete" || status === "partial" ? row.debrief_report ?? null : null,
  } });
}

export interface DebriefCtx {
  service: SupabaseClient; orch: Pick<Orchestrator, "end" | "completeDebrief" | "snapshot">; modelCalls: ModelCallLog[]; userId: string; encounterId: string;
  gate: { charge: boolean }; logCtx: Record<string, unknown>; mode: "end" | "complete"; background: boolean;
}

export async function runDebrief(c: DebriefCtx): Promise<Response> {
  const { service, orch, encounterId } = c;
  const respond = (status: string, report: unknown) => json({ ok: true, response: {
    intent: "end_case", report: report ?? null, phase: "ended", debrief_status: status, monitor: orch.snapshot(),
  } });

  const { data: claim, error } = await service.rpc("sim_debrief_claim", { p_encounter: encounterId, p_mode: c.mode });
  if (error && !isMissingFunction(error)) {
    logEvent("error", "sim_debrief_claim_failed", { ...c.logCtx, msg: error.message });
    return json({ error: "The simulation hit an error. Please try again." }, 502);
  }
  const legacy = !!error;   // migration not applied → run inline exactly as before

  if (!legacy && !claim?.claimed) {
    if (claim?.status === "complete" || claim?.status === "partial") return respond(claim.status, claim.report);
    if (claim?.status === "processing") {
      if (c.background) return respond("processing", null);
      // Old app (synchronous): wait for the debrief already being generated.
      const deadline = Date.now() + debriefWait.totalMs;
      while (Date.now() < deadline) {
        await new Promise((r) => setTimeout(r, debriefWait.pollMs));
        const { data } = await service.from("simulator_encounters").select("debrief_status, debrief_report").eq("id", encounterId).maybeSingle();
        if (data?.debrief_status === "complete" || data?.debrief_status === "partial") return respond(data.debrief_status, data.debrief_report);
        if (data?.debrief_status === "failed") break;
      }
      return requestInProgress();
    }
    return json({ error: "encounter not found" }, 404);
  }

  const startedAt = Date.now();
  const job = async (): Promise<{ status: string; report: FinalReport | null }> => {
    let report: FinalReport | null = null;
    let status = "failed";
    try {
      const alreadyEnded = orch.snapshot().status === "ended";
      report = c.mode === "complete" && alreadyEnded
        ? (await orch.completeDebrief()) ?? (claim?.report as FinalReport | null) ?? null
        : await orch.end();
      status = report && report.pending?.length ? "partial" : "complete";
      if (report?.pending?.length) logEvent("warn", "sim_debrief_partial", { ...c.logCtx, pending: report.pending.join(",") });
      return { status, report };
    } catch (e) {
      // A failed "finish the partial debrief" keeps the partial report the user already has.
      status = claim?.previous === "partial" ? "partial" : "failed";
      logEvent("error", "sim_debrief_failed", { ...c.logCtx, mode: c.mode, msg: errText(e), ms: Date.now() - startedAt });
      throw e;
    } finally {
      if (!legacy) {
        const { error: finErr } = await service.rpc("sim_debrief_finish",
          { p_encounter: encounterId, p_status: status, p_report: report, p_error: status === "failed" ? "generation_failed" : null });
        if (finErr) logEvent("error", "sim_debrief_finish_failed", { ...c.logCtx, msg: finErr.message });
      }
      // Meter the debrief's AI calls once (this run's own ref), success or not:
      // a debrief run is never re-run for the same claim, so this can't double-charge.
      if (c.gate.charge) {
        await chargeCredits(service, c.userId, "sim_action", { calls: c.modelCalls },
                            `${encounterId}:debrief-${c.mode}-${crypto.randomUUID()}`);
      }
      logEvent("info", "sim_debrief_done", { ...c.logCtx, mode: c.mode, status, ms: Date.now() - startedAt });
    }
  };

  if (c.background && !legacy) {
    runInBackground(job());
    return respond("processing", null);
  }
  try {
    const { status, report } = await job();
    return respond(status, report);
  } catch {
    return json({ error: "The simulation hit an error. Please try again." }, 502);
  }
}

