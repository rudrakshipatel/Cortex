// =============================================================================
// Cortex — Simulator Turn (Orchestrator endpoint)
//
// One HTTP turn of a simulated encounter. Auth (JWT) → verify the encounter is
// this user's → re-check Pro server-side → load/bootstrap the central Patient
// State → run the turn through the Orchestrator (which routes to the right
// agent/deterministic engine, updates state, persists events + performance) →
// return the structured response. The permanent model keys live only in server
// secrets; the client never sees them.
//
// Body: { encounter_id, case_id, input }
//   input = { text: string }
//         | { audio_base64: string, mime: string }         (voice in → voice out)
//         | { action: { type, ...params } }                (structured UI action)
//   optional: want_audio: boolean  (force TTS on the reply)
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import {
  SimulationEngine, CaseDrivenSystems, Orchestrator,
  SupabaseSimStore, buildRouter, serviceClient, loadCaseBundle, bootstrapPatientState,
  parseMedicationDeterministic, applyPatientVoice, makeInvestigationInference,
  caseScenarioText, caseGuidelinesText,
  type ModelCallLog, type ExamTechnique, type MedicationOrder,
} from "../_shared/simulator/index.ts";
import { creditGate, chargeCredits, insufficientCredits } from "../_shared/credits.ts";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

function b64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

interface TurnInput {
  text?: string;
  command?: string;                                // ACT "order anything" free text
  audio_base64?: string;
  mime?: string;
  mentor?: boolean;                                // audio is a question for Dr. Vix (not the patient)
  action?: { type: string; [k: string]: unknown };
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  // ---- Auth ----------------------------------------------------------------
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await anon.auth.getUser(token);
  if (!userData?.user) return json({ error: "Please sign in." }, 401);

  let body: { encounter_id?: string; case_id?: string; input?: TurnInput; want_audio?: boolean };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  if (!body.encounter_id || !body.case_id || !body.input) return json({ error: "missing encounter_id, case_id or input" }, 400);

  const tStart = Date.now();   // instrumentation anchor (SIM_DEBUG_TIMING)

  // RLS ensures this row exists only if it is THIS user's encounter for this case.
  const { data: enc } = await anon.from("simulator_encounters")
    .select("id, case_id").eq("id", body.encounter_id).eq("case_id", body.case_id).maybeSingle();
  if (!enc) return json({ error: "encounter not found" }, 404);

  // ---- Assemble the engine (service role, server-side secrets) -------------
  const service = serviceClient();
  const userId = userData.user.id;

  // AI credits (replaces the old Pro re-check): the free case is free for non-Pro;
  // everything else needs a positive balance.
  const gate = await creditGate(service, userId, body.case_id);
  if (!gate.allowed) return insufficientCredits();
  const bundle = await loadCaseBundle(service, body.case_id);
  if (!bundle) return json({ error: "case not found" }, 404);

  const store = new SupabaseSimStore(service);
  const state = (await store.loadState(body.encounter_id))
    ?? bootstrapPatientState(body.encounter_id, body.case_id, bundle.intro, bundle.truth);

  const modelCalls: ModelCallLog[] = [];
  const router = buildRouter(Deno.env.get, (log) => modelCalls.push(log));
  // Sex/age-appropriate patient voice (SIM_TTS_VOICES_* pools), stable per encounter.
  applyPatientVoice(router, state);
  // Investigation Result Engine: infer unauthored test results from the case the
  // admin already authored (intro + truth + guideline link) — no extra fields needed.
  const investigationInference = makeInvestigationInference(router, {
    scenario: caseScenarioText(bundle), guidelines: caseGuidelinesText(bundle),
  });
  const engine = new SimulationEngine({
    state, truth: bundle.truth, systems: new CaseDrivenSystems(), router, investigationInference,
  });

  const input = body.input;
  const ttsEnabled = !!(input.audio_base64 || body.want_audio);
  const orch = new Orchestrator({ engine, router, rubric: bundle.rubric, store, ttsEnabled, modelCalls });
  const setupMs = Date.now() - tStart;   // DB gate + case/state loads (pre-model)

  // ---- Run the turn --------------------------------------------------------
  try {
    let res;
    if (input.audio_base64 && input.mentor) {
      res = await orch.handleMentorVoice(b64ToBytes(input.audio_base64), input.mime ?? "audio/wav");
    } else if (input.audio_base64) {
      res = await orch.handleVoice(b64ToBytes(input.audio_base64), input.mime ?? "audio/webm");
    } else if (typeof input.command === "string") {
      res = await orch.handleCommand(input.command);
    } else if (typeof input.text === "string") {
      res = await orch.handleText(input.text);
    } else if (input.action) {
      res = await runAction(orch, input.action);
      await orch.persist();   // structured actions must save so results accumulate in the chart
    } else {
      return json({ error: "input needs text, audio_base64 or action" }, 400);
    }
    // Attach the live monitor snapshot (vitals + chart) to EVERY turn so the
    // immersive UI's persistent vitals strip + chart stay current.
    const responseBody: Record<string, unknown> = { ...res, monitor: orch.snapshot() };
    if (gate.charge) {
      const feature = input.mentor ? "sim_mentor" : input.action ? "sim_action" : "sim_turn";
      const charged = await chargeCredits(service, userId, feature, { calls: modelCalls }, body.encounter_id);
      if (charged.balance !== undefined) responseBody.credits = { total: charged.balance };
    }
    // Dev-only latency breakdown: setup (DB) + each model call (stt / llm / tts).
    if (Deno.env.get("SIM_DEBUG_TIMING")) {
      const calls = modelCalls.map((c) => ({ role: c.role, ms: c.latencyMs, ok: c.ok }));
      const timings = { totalMs: Date.now() - tStart, setupMs, calls };
      console.log("sim-turn timings", JSON.stringify(timings));
      responseBody.timings = timings;
    }
    return json({ ok: true, response: responseBody });
  } catch (e) {
    console.error("simulator-turn", String(e));
    return json({ error: "The simulation hit an error. Please try again." }, 502);
  }
});

/** Structured UI actions map straight to Orchestrator methods (no NL needed). */
function runAction(orch: Orchestrator, action: { type: string; [k: string]: unknown }) {
  const s = (k: string) => String(action[k] ?? "");
  switch (action.type) {
    case "ask":          return orch.askPatient(s("text"));
    case "examine":      return Promise.resolve(orch.examine(s("system"), action.technique as ExamTechnique | undefined, s("maneuver") || undefined));
    case "investigate":  return orch.investigate(s("key"));
    case "differential": return Promise.resolve(orch.differential(s("name")));
    case "diagnose":     return Promise.resolve(orch.diagnose(s("name")));
    case "treat": {
      // Parse the free text for dose/route, then overlay any explicit fields.
      const o = (action.order ?? {}) as Record<string, unknown>;
      const freeText = String(o.freeText ?? o.rawDrug ?? "");
      const parsed = parseMedicationDeterministic(freeText);
      const order: MedicationOrder = {
        ...parsed,
        rawDrug: String(o.rawDrug ?? parsed.rawDrug),
        drugId: (o.drugId as string | undefined) ?? parsed.drugId,
        route: (o.route as MedicationOrder["route"] | undefined) ?? parsed.route,
        freeText,
      };
      return Promise.resolve(orch.treat(order));
    }
    case "advance_time": return Promise.resolve(orch.advanceTime(Number(action.minutes ?? 5)));
    case "escalate":     return Promise.resolve(orch.escalate(s("value")));
    case "refer": {
      const specs = Array.isArray(action.specialties)
        ? (action.specialties as unknown[]).map((x) => String(x)).filter(Boolean)
        : (s("specialty") ? [s("specialty")] : []);
      return Promise.resolve(orch.refer(specs, s("note") || undefined));
    }
    case "transfer":     return Promise.resolve(orch.transfer(s("destination"), s("handover")));
    case "hint":         return orch.tutorTurn("hint_requested");
    case "help":         return orch.tutorTurn("student_asked_for_help");
    case "mentor":       return orch.tutorTurn("student_asked_for_help", s("text") || undefined);
    case "speak":        return orch.speak(s("text"));
    case "monitor":      return Promise.resolve({ intent: "unknown" as const, phase: "history" as const }); // no-op; the monitor snapshot is attached to every response
    case "end":          return orch.end().then((report) => ({ intent: "end_case" as const, report, phase: "ended" as const }));
    // Finish a debrief saved partial at "end" (clinical reasoning timed out).
    // report is null when nothing was pending.
    case "complete_debrief":
      return orch.completeDebrief().then((report) => ({ intent: "end_case" as const, report, phase: "ended" as const }));
    default:             return Promise.resolve({ intent: "unknown" as const, reply: `Unknown action "${action.type}".`, phase: "history" as const });
  }
}
