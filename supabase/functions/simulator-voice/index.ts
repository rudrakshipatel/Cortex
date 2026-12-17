// =============================================================================
// Cortex — Simulator Voice (low-latency streaming endpoint)
//
// A voice history-taking turn, streamed for minimal perceived latency:
//   STT → patient (Gemini STREAMING) → sentence buffer → TTS per sentence →
//   audio frames streamed to the client AS THEY ARE PRODUCED.
//
// Clinical logic is IDENTICAL to simulator-turn: the patient's structured JSON
// (reply + revealed + emotion) is still produced and parsed, and the same
// recording / physiology / persist runs. Only DELIVERY is streamed — the reply's
// sentences are spoken as they form, so audio starts before generation finishes.
//
// Response: newline-delimited JSON (application/x-ndjson), one object per line:
//   { "type": "audio", "seq": 0, "mime": "audio/mpeg", "b64": "…", "text": "…" }
//   { "type": "meta",  "heardText": "…", "reply": "…", "monitor": { … } }
//   { "type": "done" }
//   { "type": "error", "message": "…" }        (client falls back to simulator-turn)
//
// Body: { encounter_id, case_id, audio_base64, mime }  or  { …, text, stt_seconds }
//   stt_seconds — seconds of mic audio the client streamed to ElevenLabs realtime
//   STT for this turn (client-side STT is billed to us too; clamped server-side).
//
// AI credits: gated before the turn (402 insufficient_credits) and charged after
// it from the metered Gemini tokens + TTS characters + STT seconds — once per
// request_id (optional body field; reuse it when falling back to simulator-turn).
// Before streaming starts, guard failures return plain JSON errors (400 / 402 /
// 409 / 429 / 503) — see docs/production-readiness/API_CONTRACT.md.
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import {
  SimulationEngine, CaseDrivenSystems, Orchestrator,
  SupabaseSimStore, buildRouter, serviceClient, loadCaseBundle, bootstrapPatientState,
  applyPatientVoice, makeInvestigationInference, caseScenarioText, caseGuidelinesText,
  type ModelCallLog,
} from "../_shared/simulator/index.ts";
import { StateConflictError } from "../_shared/simulator/runtime.ts";
import { creditGate, chargeCredits, insufficientCredits, type ExtraSpend } from "../_shared/credits.ts";
import {
  checkInputLimits, runRequestGuard, claimRequest, finishRequest, requestInProgress,
  encounterCompleted, jsonResponse,
} from "../_shared/sim_guard.ts";
import { logEvent, errText } from "../_shared/log.ts";

const json = (b: unknown, s = 200) => jsonResponse(b, s);

function b64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
function bytesToBase64(bytes: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin);
}

// Split a reply sentence into small speakable chunks so the FIRST chunk synthesizes
// and plays quickly. Deepgram's HTTP speak returns a clip only after the WHOLE input
// is synthesized, so a short first chunk ≈ much lower first-audio latency; the client
// plays the chunks back-to-back via its clip queue. Splits on clause punctuation,
// caps long run-ons by word count, and keeps the very first chunk extra short.
function chunkForTts(sentence: string): string[] {
  const clauses = sentence.split(/(?<=[,;:—–])\s+/).map((c) => c.trim()).filter(Boolean);
  const CAP = 7;
  let out: string[] = [];
  for (const c of clauses) {
    const words = c.split(/\s+/);
    if (words.length <= CAP) out.push(c);
    else for (let i = 0; i < words.length; i += CAP) out.push(words.slice(i, i + CAP).join(" "));
  }
  out = out.filter((c) => c.length > 0);
  if (out.length && out[0].split(/\s+/).length > 5) {   // first audio ASAP
    const w = out[0].split(/\s+/);
    out = [w.slice(0, 4).join(" "), w.slice(4).join(" "), ...out.slice(1)];
  }
  return out.length ? out : [sentence];
}

Deno.serve(async (req) => {
  // Keep-warm ping (scheduled): warms the edge isolate AND the Postgres connection
  // pool so real turns don't pay cold-start setup latency. No auth, returns fast.
  if (new URL(req.url).searchParams.get("ping") === "1") {
    try { await serviceClient().from("simulator_cases").select("id").limit(1); } catch { /* ignore */ }
    return json({ ok: true, warmed: true });
  }

  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await anon.auth.getUser(token);
  if (!userData?.user) return json({ error: "Please sign in." }, 401);

  let body: { encounter_id?: string; case_id?: string; audio_base64?: string; mime?: string; text?: string;
              stt_seconds?: number; request_id?: string };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  // Accept EITHER recorded audio (server does STT) OR pre-transcribed text (client
  // did streaming STT) — the text path skips the upload + server STT entirely.
  if (!body.encounter_id || !body.case_id || (!body.audio_base64 && !body.text?.trim())) {
    return json({ error: "missing encounter_id, case_id, and audio_base64 or text" }, 400);
  }
  const limitErr = checkInputLimits({ text: body.text, audio_base64: body.audio_base64 }, body.request_id);
  if (limitErr) return limitErr;

  const tStart = Date.now();
  const encounterId = body.encounter_id;
  const requestId = typeof body.request_id === "string" ? body.request_id : undefined;

  // Setup round-trips run in PARALLEL to cut "thinking" latency (previously these
  // were four serial awaits). Ownership is still enforced — the encounter row is
  // read as the caller via RLS. Pro is enforced when the encounter is created
  // (sim_start_encounter), so the old per-turn `get_simulator_cases` Pro RPC was
  // redundant here and only added a serial round-trip; it's removed.
  const service = serviceClient();
  const store = new SupabaseSimStore(service, { requestId });
  const userId = userData.user.id;
  const logCtx = { endpoint: "simulator-voice", user_id: userId, encounter_id: encounterId, request_id: requestId,
                   client: req.headers.get("x-client-version") ?? undefined };
  let encRes, bundle, loadedState, gate;
  try {
    [encRes, bundle, loadedState, gate] = await Promise.all([
      anon.from("simulator_encounters").select("*")
        .eq("id", encounterId).eq("case_id", body.case_id).maybeSingle(),
      loadCaseBundle(service, body.case_id),
      store.loadState(encounterId),
      creditGate(service, userId, body.case_id),
    ]);
  } catch (e) {
    logEvent("error", "sim_setup_failed", { ...logCtx, msg: errText(e) });
    return json({ error: "The simulation hit an error. Please try again." }, 502);
  }
  if (!encRes.data) return json({ error: "encounter not found" }, 404);
  const enc = encRes.data as Record<string, unknown>;
  if (enc.status === "completed" || (enc.debrief_status !== undefined && enc.debrief_status !== null)) {
    logEvent("warn", "sim_turn_after_end", logCtx);
    return encounterCompleted();
  }
  if (!gate.allowed) return insufficientCredits();
  if (!bundle) return json({ error: "case not found" }, 404);
  const blocked = await runRequestGuard(service, {
    userId, encounterId, countAi: true, checkOverdraft: gate.charge, endpoint: "simulator-voice",
  });
  if (blocked) return blocked;

  // Request de-duplication: a replay of a finished voice turn returns its text
  // result (no audio); a duplicate still running gets 409.
  let claimed = false;
  if (requestId) {
    const c = await claimRequest(service, encounterId, requestId, userId);
    if (c.state === "processing") return requestInProgress();
    if (c.state === "forbidden") return json({ error: "forbidden" }, 403);
    if (c.state === "done") {
      logEvent("info", "sim_voice_replayed", logCtx);
      const meta = { type: "meta", replayed: true, ...(c.response ?? {}) };
      return new Response(JSON.stringify(meta) + "\n" + JSON.stringify({ type: "done" }) + "\n",
        { headers: { "Content-Type": "application/x-ndjson", "Cache-Control": "no-cache" } });
    }
    claimed = c.state === "new";
  }
  const state = loadedState
    ?? bootstrapPatientState(encounterId, body.case_id, bundle.intro, bundle.truth);

  const modelCalls: ModelCallLog[] = [];
  const router = buildRouter(Deno.env.get, (log) => modelCalls.push(log));
  // Give this patient a sex/age-appropriate voice (from SIM_TTS_VOICES_* pools),
  // stable across the encounter. No-op unless the pools are configured.
  applyPatientVoice(router, state);
  const investigationInference = makeInvestigationInference(router, {
    scenario: caseScenarioText(bundle), guidelines: caseGuidelinesText(bundle),
  });
  const engine = new SimulationEngine({
    state, truth: bundle.truth, systems: new CaseDrivenSystems(), router, investigationInference,
  });
  // ttsEnabled=false: we synthesize per sentence ourselves and stream the audio.
  const orch = new Orchestrator({ engine, router, rubric: bundle.rubric, store, ttsEnabled: false, modelCalls });

  const encoder = new TextEncoder();
  const debug = !!Deno.env.get("SIM_DEBUG_TIMING");
  const setupMs = Date.now() - tStart;   // auth + DB gate + case/state loads (pre-STT)

  const stream = new ReadableStream({
    async start(controller) {
      const write = (obj: unknown) => controller.enqueue(encoder.encode(JSON.stringify(obj) + "\n"));

      // Serialize per-sentence TTS so audio frames stay in order, without blocking
      // the Gemini stream (each sentence synthesizes as the next is still forming).
      let seq = 0;
      let firstAudioAt = 0;
      const emitClip = (bytes: Uint8Array) => {
        if (!firstAudioAt) firstAudioAt = Date.now();
        write({ type: "audio", seq: seq++, mime: "audio/mpeg", b64: bytesToBase64(bytes) });
      };

      // Streaming TTS session (ElevenLabs WebSocket) when configured; else null →
      // fall back to per-sentence HTTP synthesis. Either way the client receives
      // complete per-sentence audio clips.
      // WebSocket streaming TTS is opt-in via SIM_TTS_STREAM=1 — it swallows provider
      // errors; the HTTP per-sentence path below surfaces them (and logs them).
      const ttsSession = Deno.env.get("SIM_TTS_STREAM") === "1" ? await router.openTtsStream(emitClip) : null;
      // Pre-warm the Deepgram TTS TLS connection (Tokyo→US handshake ~0.4s) NOW, in
      // parallel with STT/Gemini, so the first real audio chunk reuses a warm socket
      // instead of paying the handshake on the critical path. Fire-and-forget.
      if (!ttsSession) { router.synthesize(".").catch(() => {}); }
      let ttsChain: Promise<void> = Promise.resolve();
      const synthChunk = (chunk: string) => {
        ttsChain = ttsChain.then(async () => {
          try { emitClip((await router.synthesize(chunk)).audio); }
          catch (e) {
            logEvent("error", "sim_voice_tts_failed", { ...logCtx, msg: errText(e) });   // e.g. ElevenLabs 402
            write({ type: "ttsError", message: String(e).slice(0, 200) });
          }
        });
      };
      const onSentence = (sentence: string) => {
        const s = sentence.trim();
        if (!s) return;
        if (ttsSession) {
          ttsSession.push(s + " ");
        } else {
          // Split into small chunks so the FIRST chunk synthesizes + plays fast
          // (Deepgram HTTP returns a whole clip only after full synth, so a short
          // first chunk = much lower first-audio latency). Clips play back-to-back
          // via the client queue, preserving order.
          for (const chunk of chunkForTts(s)) synthChunk(chunk);
        }
      };

      let res;
      let failure: unknown;
      try {
        const audio = body.audio_base64 ? b64ToBytes(body.audio_base64) : new Uint8Array(0);
        res = await orch.handleVoiceStreaming(audio, body.mime ?? "audio/wav", onSentence, body.text);
      } catch (e) {
        failure = e;
      }
      try {
        // Flush all audio (also after a failure: clips already queued still play).
        try { if (ttsSession) { await ttsSession.finish(); } else { await ttsChain; } }
        catch (e) { logEvent("warn", "sim_voice_tts_flush_failed", { ...logCtx, msg: errText(e) }); }
        if (failure || !res) {
          if (claimed) await finishRequest(service, encounterId, requestId!, false);
          const conflict = failure instanceof StateConflictError;
          logEvent(conflict ? "warn" : "error", conflict ? "sim_voice_state_conflict"
                   : /timed? ?out|timeout|abort/i.test(errText(failure)) ? "sim_voice_timeout" : "sim_voice_failed",
                   { ...logCtx, msg: errText(failure), unbilled_calls: modelCalls.filter((c) => c.usage).length,
                     ms: Date.now() - tStart });
          write({ type: "error", ...(conflict ? { code: "state_conflict" } : {}),
                  message: "The simulation hit an error. Please try again." });
          return;
        }
        // Meter this turn ONCE: Gemini tokens + TTS chars + server STT (all in
        // modelCalls — persist() no longer empties it) + client realtime STT seconds.
        if (gate.charge) {
          const sttSec = Math.min(Math.max(Number(body.stt_seconds) || 0, 0), 120);
          const extra: ExtraSpend[] = body.text && sttSec > 0
            ? [{ kind: "stt", model: "elevenlabs", seconds: sttSec }] : [];
          const charged = await chargeCredits(service, userId, "sim_voice", { calls: modelCalls, extra },
                                              `${encounterId}:${requestId ?? crypto.randomUUID()}`);
          if (charged.balance !== undefined) write({ type: "credits", total: charged.balance });
        }
        const meta = { heardText: res.heardText ?? "", reply: res.reply ?? "", monitor: orch.snapshot(),
                       ...(res.voiceError ? { voiceError: res.voiceError } : {}) };
        write({ type: "meta", ...meta });
        if (res.voiceError) logEvent("warn", "sim_voice_provider_error", { ...logCtx, msg: res.voiceError });
        if (debug) {
          const timings = {
            setupMs,                                         // DB gate + case/state loads (pre-STT)
            ...(res.voiceTimings ?? {}),                     // sttMs, ttftMs, firstTextMs, geminiMs
            firstAudioMs: firstAudioAt ? firstAudioAt - tStart : null,   // turn-start → first audio frame
            totalMs: Date.now() - tStart,
          };
          console.log("sim-voice timings", JSON.stringify(timings));
          write({ type: "timings", ...timings });
        }
        if (claimed) await finishRequest(service, encounterId, requestId!, true, meta);
        write({ type: "done" });
      } catch (e) {
        logEvent("error", "sim_voice_failed", { ...logCtx, msg: errText(e) });
        write({ type: "error", message: "The simulation hit an error. Please try again." });
      } finally {
        controller.close();
      }
    },
  });

  return new Response(stream, { headers: { "Content-Type": "application/x-ndjson", "Cache-Control": "no-cache" } });
});
