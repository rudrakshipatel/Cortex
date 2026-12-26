// =============================================================================
// Curion — AMC station turn (exam mode). NEW endpoint, separate from the
// simulator: it never touches simulator_cases / encounters or their prompts.
//
// POST { action: "turn", attempt_id, task_index, at_second, text, typed?, stt_seconds?, request_id? }
//   Records what the candidate said under its task, then — depending on the
//   task's "who answers" — streams the reply:
//     patient           → the AMC simulated patient (history / counselling)
//     patient_scripted  → only the patient's scripted reactions (or silence)
//     examiner          → the examiner gives ONLY the finding asked about
//     nobody            → recorded only (explain investigation, diagnosis, …)
//   "Yeah", "okay" or half a sentence gets no reply: they keep listening
//   (the reply is ""; see _shared/amc/listen.ts).
//   Response: NDJSON, the same frames as simulator-voice:
//     {type:"audio",seq,mime,b64} … {type:"credits",total} {type:"meta",reply,speaker} {type:"done"} | {type:"error",message}
//
// POST { action: "lines", attempt_id }  → { lines } (what was recorded, for resume)
// POST { action: "abandon", attempt_id } → { ok }
//
// Credits: same gate / guard / idempotent charge as the simulator, keyed on the
// AMC attempt (ref "<attempt_id>:<request_id>").
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { buildRouter, serviceClient, pickPatientVoice, type ModelCallLog } from "../_shared/simulator/index.ts";
import { chargeCredits, insufficientCredits, type ExtraSpend } from "../_shared/credits.ts";
import { INPUT_LIMITS, jsonResponse, runRequestGuard, errorResponse } from "../_shared/sim_guard.ts";
import { logEvent, errText } from "../_shared/log.ts";
import { addLines, amcCreditGate, examinerVoice, loadLines, loadOwnAttempt, loadStation, proRequiredResponse } from "../_shared/amc/store.ts";
import { examinerSystem, isListeningTask, patientSystem, scriptedPatientSystem } from "../_shared/amc/prompts.ts";
import { insideDirection, isQuestion, isSilent, spokenOnly, staysQuiet } from "../_shared/amc/listen.ts";
import type { AttemptLine } from "../_shared/amc/types.ts";

const json = (b: unknown, s = 200) => jsonResponse(b, s);

function bytesToBase64(bytes: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin);
}

Deno.serve(async (req) => {
  if (new URL(req.url).searchParams.get("ping") === "1") return json({ ok: true });
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await anon.auth.getUser(token);
  if (!userData?.user) return json({ error: "Please sign in." }, 401);
  const userId = userData.user.id;

  let body: { action?: string; attempt_id?: string; task_index?: number; at_second?: number; text?: string;
              typed?: boolean; stt_seconds?: number; request_id?: string };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  if (!body.attempt_id) return json({ error: "missing attempt_id" }, 400);

  const service = serviceClient();
  const attempt = await loadOwnAttempt(service, body.attempt_id, userId);
  if (!attempt) return json({ error: "attempt not found" }, 404);

  if (body.action === "lines") return json({ lines: await loadLines(service, attempt.id) });
  if (body.action === "abandon") {
    if (attempt.status === "active") {
      await service.from("amc_attempts").update({ status: "abandoned", ended_at: new Date().toISOString() }).eq("id", attempt.id);
    }
    return json({ ok: true });
  }
  if (body.action !== "turn") return json({ error: "unknown action" }, 400);

  if (attempt.status !== "active") return errorResponse(409, "encounter_completed", "This station has already finished.");
  const text = (body.text ?? "").trim();
  if (!text) return json({ error: "missing text" }, 400);
  if (text.length > INPUT_LIMITS.text) return errorResponse(400, "input_too_long", `That's too long — please keep it under ${INPUT_LIMITS.text} characters.`);
  const requestId = typeof body.request_id === "string" && body.request_id.length >= 8 && body.request_id.length <= 64
    ? body.request_id : crypto.randomUUID();

  const station = await loadStation(service, attempt.station_id);
  if (!station) return json({ error: "station not found" }, 404);
  const taskIndex = Number(body.task_index);
  const task = station.tasks[taskIndex];
  if (!Number.isInteger(taskIndex) || !task) return json({ error: "bad task_index" }, 400);
  const atSecond = Math.max(0, Math.min(task.seconds, Math.round(Number(body.at_second) || 0)));
  // Diagnosis told to the patient: the patient only listens — no reply, no AI.
  const listening = isListeningTask(task);
  const answers = listening ? "nobody" : task.who_answers;
  const getsReply = answers !== "nobody";
  const previous = await loadLines(service, attempt.id);
  // Nothing to answer yet ("yeah", half a sentence): recorded, no reply, no AI.
  const inTask = previous.filter((l) => l.task_index === taskIndex);
  const lastAt = inTask.findLastIndex((l) => l.speaker !== "candidate");
  const usesAi = getsReply && !staysQuiet(text, inTask[lastAt]?.text ?? "", inTask.slice(lastAt + 1).map((l) => l.text));

  const gate = await amcCreditGate(service, userId, station.id);
  if (gate.proRequired) return proRequiredResponse();
  if (!gate.allowed) return insufficientCredits();
  const blocked = await runRequestGuard(service, {
    userId, encounterId: attempt.id, countAi: usesAi, checkOverdraft: gate.charge, endpoint: "amc-station",
  });
  if (blocked) return blocked;

  const logCtx = { endpoint: "amc-station", user_id: userId, attempt_id: attempt.id, task: taskIndex, request_id: requestId };
  const candidateLine: AttemptLine = { task_index: taskIndex, speaker: "candidate", text, at_second: atSecond, typed: body.typed === true };
  await addLines(service, attempt.id, [candidateLine]);

  const modelCalls: ModelCallLog[] = [];
  const router = buildRouter(Deno.env.get, (log) => modelCalls.push(log));
  const conv = router.spec("patient_conversation");
  conv.model = Deno.env.get("AMC_MODEL_PATIENT") ?? conv.model;
  conv.temperature = 0.4;
  conv.maxTokens = 400;
  const tts = router.spec("tts");
  if (answers === "examiner") {
    const v = examinerVoice(Deno.env.get, tts.provider);
    if (v) { if (tts.provider === "deepgram") tts.model = v; else tts.voice = v; }
  } else if (answers !== "nobody") {
    const p = station.patient ?? {};
    const v = pickPatientVoice({ sex: String(p.sex ?? ""), age: Number(p.age) || undefined, seed: station.id });
    if (v) { if (tts.provider === "deepgram") tts.model = v; else tts.voice = v; }
  }

  // The conversation the responder remembers: everything said to the patient
  // across the station (patient modes), or this task only (examiner).
  const relevant = [...previous, candidateLine].filter((l) => {
    const t = station.tasks[l.task_index];
    if (!t) return false;
    return answers === "examiner" ? l.task_index === taskIndex : t.talks_to === "patient";
  });
  const messages = relevant.map((l) => ({
    role: (l.speaker === "candidate" ? "user" : "assistant") as "user" | "assistant",
    content: l.speaker === "candidate" ? l.text : spokenOnly(l.text),
  })).filter((m) => m.content);
  // A question is always answered; only other lines leave the choice to the AI.
  const mayStayQuiet = !isQuestion(text);
  const system = answers === "examiner" ? examinerSystem(station, task, mayStayQuiet)
    : answers === "patient_scripted" ? scriptedPatientSystem(station, task)
    : patientSystem(station, task, mayStayQuiet);
  const speaker = answers === "examiner" ? "examiner" : "patient";

  const encoder = new TextEncoder();
  const stream = new ReadableStream({
    async start(controller) {
      const write = (o: unknown) => controller.enqueue(encoder.encode(JSON.stringify(o) + "\n"));
      let seq = 0;
      let ttsChain: Promise<void> = Promise.resolve();
      const speak = (s: string) => {
        const clean = isSilent(s) ? "" : spokenOnly(s);
        if (!clean) return;
        ttsChain = ttsChain.then(async () => {
          try { write({ type: "audio", seq: seq++, mime: "audio/mpeg", b64: bytesToBase64((await router.synthesize(clean)).audio) }); }
          catch (e) { logEvent("error", "amc_tts_failed", { ...logCtx, msg: errText(e) }); write({ type: "ttsError", message: String(e).slice(0, 200) }); }
        });
      };
      try {
        let reply = "";
        if (usesAi) {
          if (answers === "patient_scripted") {
            const r = await router.run("patient_conversation", { system, messages, timeoutMs: 25_000 });
            reply = isSilent(r.text) ? "" : spokenOnly(r.text);
            if (reply) speak(reply);
          } else {
            let buf = "";
            const r = await router.runStreaming("patient_conversation", { system, messages, timeoutMs: 25_000 }, (d) => {
              buf += d;
              let m: RegExpMatchArray | null;
              while ((m = buf.match(/^([\s\S]*?[.!?…])(\s+|$)/)) && m[0].length < buf.length && !insideDirection(m[0])) {
                speak(m[1]); buf = buf.slice(m[0].length);
              }
            });
            reply = isSilent(r.text) ? "" : spokenOnly(r.text);
            speak(buf);
          }
          await ttsChain;
          if (reply) await addLines(service, attempt.id, [{ task_index: taskIndex, speaker, text: reply, at_second: atSecond, typed: false }]);
        }
        if (gate.charge) {
          const sttSec = Math.min(Math.max(Number(body.stt_seconds) || 0, 0), 120);
          const extra: ExtraSpend[] = sttSec > 0 ? [{ kind: "stt", model: "elevenlabs", seconds: sttSec }] : [];
          const charged = await chargeCredits(service, userId, "amc_station", { calls: modelCalls, extra }, `${attempt.id}:${requestId}`);
          if (charged.balance !== undefined) write({ type: "credits", total: charged.balance });
        }
        write({ type: "meta", reply, speaker: reply ? speaker : null, recorded: true });
        write({ type: "done" });
      } catch (e) {
        logEvent("error", "amc_turn_failed", { ...logCtx, msg: errText(e) });
        write({ type: "error", message: "The station hit an error. Please try again." });
      } finally {
        controller.close();
      }
    },
  });
  return new Response(stream, { headers: { "Content-Type": "application/x-ndjson", "Cache-Control": "no-cache" } });
});
