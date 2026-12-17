// =============================================================================
// Cortex Simulation Engine — Provider Adapters
//
// Concrete implementations of the Model Router's provider interfaces. Each takes
// its API key by constructor (the Deno wiring in runtime.ts reads the key from a
// server-side secret — keys NEVER reach the client). Adding a new provider means
// adding one adapter here and registering it; no agent or engine change.
// =============================================================================

import type {
  ModelSpec, ModelRequest, ModelResponse, ModelUsage,
  TextModelProvider, SttProvider, TtsProvider, TtsStreamSession,
} from "./model_router.ts";

function b64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/** Wrap raw little-endian PCM16 samples in a minimal WAV container so the audio is
 *  a self-contained, playable clip (the iOS client plays WAV via AVAudioPlayer). */
function wavFromPcm16(pcm: Uint8Array, sampleRate: number, channels = 1): Uint8Array {
  const blockAlign = channels * 2;
  const header = new ArrayBuffer(44);
  const dv = new DataView(header);
  const w = (o: number, s: string) => { for (let i = 0; i < s.length; i++) dv.setUint8(o + i, s.charCodeAt(i)); };
  w(0, "RIFF"); dv.setUint32(4, 36 + pcm.length, true); w(8, "WAVE");
  w(12, "fmt "); dv.setUint32(16, 16, true); dv.setUint16(20, 1, true); // PCM
  dv.setUint16(22, channels, true); dv.setUint32(24, sampleRate, true);
  dv.setUint32(28, sampleRate * blockAlign, true); dv.setUint16(32, blockAlign, true); dv.setUint16(34, 16, true);
  w(36, "data"); dv.setUint32(40, pcm.length, true);
  const out = new Uint8Array(44 + pcm.length);
  out.set(new Uint8Array(header), 0); out.set(pcm, 44);
  return out;
}

function tryParseJson(text: string): unknown {
  try { return JSON.parse(text); } catch { /* fallthrough */ }
  // Tolerate models that wrap JSON in ```json … ``` fences.
  const m = text.match(/```(?:json)?\s*([\s\S]*?)```/);
  if (m) { try { return JSON.parse(m[1]); } catch { /* ignore */ } }
  return undefined;
}

/** fetch with a hard timeout, so a stalled model call can never hang a turn or
 *  the end-of-case debrief (it aborts and the caller degrades gracefully). */
const STT_TIMEOUT_MS = 20_000;   // audio ≤ 120 s; STT normally returns in < 2 s
const TTS_TIMEOUT_MS = 20_000;   // one sentence/reply; normally < 1 s

async function fetchWithTimeout(url: string, opts: RequestInit, ms: number, external?: AbortSignal): Promise<Response> {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), ms);
  if (external) {
    if (external.aborted) ctrl.abort();
    else external.addEventListener("abort", () => ctrl.abort(), { once: true });
  }
  try {
    return await fetch(url, { ...opts, signal: ctrl.signal });
  } finally {
    clearTimeout(timer);
  }
}

// ---- OpenAI (Chat Completions) --------------------------------------------

export class OpenAITextProvider implements TextModelProvider {
  readonly name = "openai" as const;
  constructor(private readonly apiKey: string) {}

  async complete(spec: ModelSpec, req: ModelRequest): Promise<ModelResponse> {
    const messages = [
      ...(req.system ? [{ role: "system", content: req.system }] : []),
      ...req.messages,
    ];
    const body: Record<string, unknown> = { model: spec.model, messages };
    // GPT-5 / o-series reasoning models only accept the default temperature (1) and
    // reject any custom value with a 400 — so only send temperature to models that
    // support it.
    const supportsTemperature = !/^(gpt-5|o1|o3|o4)/i.test(spec.model);
    const temp = req.temperature ?? spec.temperature;
    if (supportsTemperature && temp !== undefined && temp !== null) body.temperature = temp;
    if (req.maxTokens ?? spec.maxTokens) body.max_completion_tokens = req.maxTokens ?? spec.maxTokens;
    if (req.json) body.response_format = { type: "json_object" };

    // A caller-set deadline is enforced by the router; the network timeout sits
    // just past it so the request is still cancelled. Otherwise unchanged.
    const timeoutMs = req.timeoutMs ? req.timeoutMs + 2_000
      : (req.maxTokens ?? spec.maxTokens ?? 0) >= 12000 ? 45_000 : 15_000;
    const res = await fetchWithTimeout("https://api.openai.com/v1/chat/completions", {
      method: "POST",
      headers: { Authorization: `Bearer ${this.apiKey}`, "Content-Type": "application/json" },
      body: JSON.stringify(body),
    }, timeoutMs, req.signal);
    if (!res.ok) throw new Error(`OpenAI ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const data = await res.json();
    const text: string = data.choices?.[0]?.message?.content ?? "";
    return {
      text,
      json: req.json ? tryParseJson(text) : undefined,
      usage: { inputTokens: data.usage?.prompt_tokens, outputTokens: data.usage?.completion_tokens },
    };
  }
}

// ---- Google Gemini (generateContent) --------------------------------------

export class GeminiTextProvider implements TextModelProvider {
  readonly name = "gemini" as const;
  constructor(private readonly apiKey: string) {}

  async complete(spec: ModelSpec, req: ModelRequest): Promise<ModelResponse> {
    const contents = req.messages.map((m) => ({
      role: m.role === "assistant" ? "model" : "user",
      parts: [{ text: m.content }],
    }));
    const generationConfig: Record<string, unknown> = {};
    if (req.temperature ?? spec.temperature) generationConfig.temperature = req.temperature ?? spec.temperature;
    if (req.maxTokens ?? spec.maxTokens) generationConfig.maxOutputTokens = req.maxTokens ?? spec.maxTokens;
    if (req.json) generationConfig.responseMimeType = "application/json";
    if (spec.thinkingBudget !== undefined) generationConfig.thinkingConfig = { thinkingBudget: spec.thinkingBudget };

    const body: Record<string, unknown> = { contents, generationConfig };
    if (req.system) body.systemInstruction = { parts: [{ text: req.system }] };

    const url = `https://generativelanguage.googleapis.com/v1beta/models/${spec.model}:generateContent?key=${this.apiKey}`;
    // A caller-set deadline is enforced by the router; the network timeout sits
    // just past it so the request is still cancelled. Otherwise unchanged.
    const timeoutMs = req.timeoutMs ? req.timeoutMs + 2_000
      : (req.maxTokens ?? spec.maxTokens ?? 0) >= 12000 ? 45_000 : 15_000;
    const res = await fetchWithTimeout(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
    }, timeoutMs, req.signal);
    if (!res.ok) throw new Error(`Gemini ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const data = await res.json();
    const text: string = data.candidates?.[0]?.content?.parts?.map((p: { text?: string }) => p.text ?? "").join("") ?? "";
    return {
      text,
      json: req.json ? tryParseJson(text) : undefined,
      usage: {
        inputTokens: data.usageMetadata?.promptTokenCount,
        // Thinking tokens are billed as output.
        outputTokens: (data.usageMetadata?.candidatesTokenCount ?? 0) + (data.usageMetadata?.thoughtsTokenCount ?? 0),
      },
    };
  }

  /** Streaming completion: yields text deltas via `onDelta` as they arrive, and
   *  returns the full ModelResponse at the end. Same request shape as complete(),
   *  so the model output (and any JSON we parse from it) is unchanged. */
  async streamComplete(spec: ModelSpec, req: ModelRequest, onDelta: (t: string) => void): Promise<ModelResponse> {
    const contents = req.messages.map((m) => ({
      role: m.role === "assistant" ? "model" : "user",
      parts: [{ text: m.content }],
    }));
    const generationConfig: Record<string, unknown> = {};
    if (req.temperature ?? spec.temperature) generationConfig.temperature = req.temperature ?? spec.temperature;
    if (req.maxTokens ?? spec.maxTokens) generationConfig.maxOutputTokens = req.maxTokens ?? spec.maxTokens;
    if (req.json) generationConfig.responseMimeType = "application/json";
    if (spec.thinkingBudget !== undefined) generationConfig.thinkingConfig = { thinkingBudget: spec.thinkingBudget };
    const body: Record<string, unknown> = { contents, generationConfig };
    if (req.system) body.systemInstruction = { parts: [{ text: req.system }] };

    const url = `https://generativelanguage.googleapis.com/v1beta/models/${spec.model}:streamGenerateContent?alt=sse&key=${this.apiKey}`;
    // Hard timeouts: 15 s to the first byte, then 20 s max idle between chunks, so a
    // stalled stream can never hang the voice turn (the request is ABORTED, not
    // left running behind a client-side deadline).
    const ctrl = new AbortController();
    let idle = setTimeout(() => ctrl.abort(new Error("Gemini stream timeout (no response)")), req.timeoutMs ?? 15_000);
    const bump = () => { clearTimeout(idle); idle = setTimeout(() => ctrl.abort(new Error("Gemini stream timeout (idle)")), 20_000); };
    let res: Response;
    try {
      res = await fetch(url, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(body),
        signal: ctrl.signal,
      });
    } catch (e) { clearTimeout(idle); throw e; }
    bump();
    if (!res.ok || !res.body) { clearTimeout(idle); throw new Error(`Gemini stream ${res.status}: ${(await res.text().catch(() => "")).slice(0, 300)}`); }

    const reader = res.body.pipeThrough(new TextDecoderStream()).getReader();
    let buffer = "";
    let full = "";
    let usage: ModelUsage | undefined;
    try { while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      bump();
      buffer += value;
      // SSE frames are separated by blank lines; each carries `data: {json}`.
      let nl: number;
      while ((nl = buffer.indexOf("\n")) >= 0) {
        const line = buffer.slice(0, nl).trim();
        buffer = buffer.slice(nl + 1);
        if (!line.startsWith("data:")) continue;
        const payload = line.slice(5).trim();
        if (!payload || payload === "[DONE]") continue;
        try {
          const obj = JSON.parse(payload);
          const delta: string = obj.candidates?.[0]?.content?.parts?.map((p: { text?: string }) => p.text ?? "").join("") ?? "";
          // usageMetadata is cumulative; the last frame carries the final counts.
          if (obj.usageMetadata) usage = {
            inputTokens: obj.usageMetadata.promptTokenCount,
            outputTokens: (obj.usageMetadata.candidatesTokenCount ?? 0) + (obj.usageMetadata.thoughtsTokenCount ?? 0),
          };
          if (delta) { full += delta; onDelta(delta); }
        } catch { /* partial JSON across chunks — ignore, next read completes it */ }
      }
    } } finally { clearTimeout(idle); }
    return { text: full, json: req.json ? tryParseJson(full) : undefined, usage };
  }
}

// ---- Anthropic (Messages) --------------------------------------------------

export class AnthropicTextProvider implements TextModelProvider {
  readonly name = "anthropic" as const;
  constructor(private readonly apiKey: string) {}

  async complete(spec: ModelSpec, req: ModelRequest): Promise<ModelResponse> {
    const body: Record<string, unknown> = {
      model: spec.model,
      max_tokens: req.maxTokens ?? spec.maxTokens ?? 1024,
      messages: req.messages.map((m) => ({
        role: m.role === "assistant" ? "assistant" : "user",
        content: m.content,
      })),
    };
    // Anthropic wants JSON steered via the system prompt (no json response mode).
    const sys = [req.system, req.json ? "Respond with a single valid JSON object and nothing else." : ""]
      .filter(Boolean).join("\n\n");
    if (sys) body.system = sys;
    if (req.temperature ?? spec.temperature) body.temperature = req.temperature ?? spec.temperature;

    const res = await fetchWithTimeout("https://api.anthropic.com/v1/messages", {
      method: "POST",
      headers: {
        "x-api-key": this.apiKey,
        "anthropic-version": "2023-06-01",
        "Content-Type": "application/json",
      },
      body: JSON.stringify(body),
    }, 45_000, req.signal);
    if (!res.ok) throw new Error(`Anthropic ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const data = await res.json();
    const text: string = (data.content ?? []).map((b: { text?: string }) => b.text ?? "").join("");
    return {
      text,
      json: req.json ? tryParseJson(text) : undefined,
      usage: { inputTokens: data.usage?.input_tokens, outputTokens: data.usage?.output_tokens },
    };
  }
}

// ---- OpenAI STT (transcriptions) ------------------------------------------

export class OpenAISttProvider implements SttProvider {
  readonly name = "openai" as const;
  constructor(private readonly apiKey: string) {}

  async transcribe(spec: ModelSpec, audio: Uint8Array, mime: string): Promise<{ text: string }> {
    const form = new FormData();
    form.append("model", spec.model);
    form.append("file", new Blob([audio as BlobPart], { type: mime }), "audio");
    const res = await fetchWithTimeout("https://api.openai.com/v1/audio/transcriptions", {
      method: "POST",
      headers: { Authorization: `Bearer ${this.apiKey}` },
      body: form,
    }, STT_TIMEOUT_MS);
    if (!res.ok) throw new Error(`OpenAI STT ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const data = await res.json();
    return { text: data.text ?? "" };
  }
}

// ---- OpenAI TTS (speech) ---------------------------------------------------

export class OpenAITtsProvider implements TtsProvider {
  readonly name = "openai" as const;
  constructor(private readonly apiKey: string) {}

  async synthesize(spec: ModelSpec, text: string): Promise<{ audio: Uint8Array; mime: string }> {
    const format = spec.audioFormat ?? "mp3";
    const res = await fetchWithTimeout("https://api.openai.com/v1/audio/speech", {
      method: "POST",
      headers: { Authorization: `Bearer ${this.apiKey}`, "Content-Type": "application/json" },
      body: JSON.stringify({ model: spec.model, input: text, voice: spec.voice ?? "alloy", response_format: format }),
    }, TTS_TIMEOUT_MS);
    if (!res.ok) throw new Error(`OpenAI TTS ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const buf = new Uint8Array(await res.arrayBuffer());
    return { audio: buf, mime: format === "mp3" ? "audio/mpeg" : `audio/${format}` };
  }
}

// ---- Deepgram STT (Nova-3, multilingual) ----------------------------------

export class DeepgramSttProvider implements SttProvider {
  readonly name = "deepgram" as const;
  constructor(private readonly apiKey: string) {}

  async transcribe(spec: ModelSpec, audio: Uint8Array, mime: string): Promise<{ text: string }> {
    const params = new URLSearchParams({ model: spec.model || "nova-3", smart_format: "true" });
    if (spec.language) params.set("language", spec.language);   // "multi" = multilingual
    const res = await fetchWithTimeout(`https://api.deepgram.com/v1/listen?${params.toString()}`, {
      method: "POST",
      headers: { Authorization: `Token ${this.apiKey}` },
      body: new Blob([audio as BlobPart], { type: mime || "audio/wav" }),
    }, STT_TIMEOUT_MS);
    if (!res.ok) throw new Error(`Deepgram STT ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const data = await res.json();
    const alt = data?.results?.channels?.[0]?.alternatives?.[0];
    const text: string = alt?.transcript ?? "";
    const confidence: number = typeof alt?.confidence === "number" ? alt.confidence : 1;
    // Drop low-confidence transcripts (garbled background noise / distant chatter)
    // so the patient doesn't respond to speech that wasn't clearly the doctor.
    if (text && confidence < 0.55) return { text: "" };
    return { text };
  }
}

// ---- Deepgram TTS (Aura-2) ------------------------------------------------

export class DeepgramTtsProvider implements TtsProvider {
  readonly name = "deepgram" as const;
  constructor(private readonly apiKey: string) {}

  async synthesize(spec: ModelSpec, text: string): Promise<{ audio: Uint8Array; mime: string }> {
    const model = spec.model || "aura-2-thalia-en";
    const DEFAULT_VOICE = "aura-2-thalia-en";
    const call = async (m: string): Promise<Uint8Array> => {
      const res = await fetchWithTimeout(
        `https://api.deepgram.com/v1/speak?model=${encodeURIComponent(m)}&encoding=mp3`,
        {
          method: "POST",
          headers: { Authorization: `Token ${this.apiKey}`, "Content-Type": "application/json" },
          body: JSON.stringify({ text }),
        }, TTS_TIMEOUT_MS,
      );
      if (!res.ok) throw new Error(`Deepgram TTS ${res.status}: ${(await res.text()).slice(0, 300)}`);
      return new Uint8Array(await res.arrayBuffer());
    };
    try {
      return { audio: await call(model), mime: "audio/mpeg" };
    } catch (e) {
      // A bad/unavailable voice id must never silence the patient — retry once with
      // the known-good default voice so audio always plays.
      if (model !== DEFAULT_VOICE) {
        console.error(`Deepgram voice "${model}" failed, falling back to ${DEFAULT_VOICE}`, String(e));
        return { audio: await call(DEFAULT_VOICE), mime: "audio/mpeg" };
      }
      throw e;
    }
  }

  /** Low-latency streaming TTS over Deepgram's WebSocket Speak API. Keeps one
   *  connection open for the turn and emits one WAV clip per pushed sentence as
   *  soon as Deepgram finishes synthesizing it (no per-sentence HTTP handshake).
   *  Gated behind SIM_TTS_STREAM=1 so the proven per-sentence HTTP path stays the
   *  default; if this throws, the router's openTtsStream falls back to HTTP. */
  async openStream(spec: ModelSpec, onClip: (bytes: Uint8Array) => void): Promise<TtsStreamSession> {
    if (Deno.env.get("SIM_TTS_STREAM") !== "1") throw new Error("Deepgram TTS streaming disabled");
    const model = spec.model || "aura-2-thalia-en";
    const sampleRate = 24000;
    const url = `wss://api.deepgram.com/v1/speak?model=${encodeURIComponent(model)}`
      + `&encoding=linear16&sample_rate=${sampleRate}`;
    const ws = new WebSocket(url, ["token", this.apiKey]);
    ws.binaryType = "arraybuffer";

    let cur: Uint8Array[] = [];
    let pending = 0;          // pushed sentences awaiting their "Flushed"
    let closed = false;
    let resolveAll: () => void = () => {};
    const allDone = new Promise<void>((r) => { resolveAll = r; });

    const emitSegment = () => {
      const total = cur.reduce((n, c) => n + c.length, 0);
      if (total > 0) {
        const pcm = new Uint8Array(total);
        let o = 0; for (const c of cur) { pcm.set(c, o); o += c.length; }
        onClip(wavFromPcm16(pcm, sampleRate, 1));
      }
      cur = [];
      if (pending > 0) pending--;
      if (closed && pending <= 0) resolveAll();
    };

    await new Promise<void>((resolve, reject) => {
      ws.onopen = () => resolve();
      ws.onerror = () => reject(new Error("Deepgram TTS WS failed to open"));
    });

    ws.onmessage = (ev) => {
      if (typeof ev.data === "string") {
        try { if ((JSON.parse(ev.data) as { type?: string }).type === "Flushed") emitSegment(); }
        catch { /* ignore non-JSON control frames */ }
      } else {
        cur.push(new Uint8Array(ev.data as ArrayBuffer));   // raw PCM16 chunk
      }
    };
    ws.onclose = () => { closed = true; if (cur.length) emitSegment(); resolveAll(); };

    return {
      push(text: string) {
        pending++;
        ws.send(JSON.stringify({ type: "Speak", text }));
        ws.send(JSON.stringify({ type: "Flush" }));
      },
      async finish() {
        closed = true;
        try { ws.send(JSON.stringify({ type: "Close" })); } catch { /* */ }
        await Promise.race([allDone, new Promise<void>((r) => setTimeout(r, 8000))]);
        try { ws.close(); } catch { /* */ }
      },
    };
  }
}

// ---- ElevenLabs STT (Scribe) ----------------------------------------------

export class ElevenLabsSttProvider implements SttProvider {
  readonly name = "elevenlabs" as const;
  constructor(private readonly apiKey: string) {}

  async transcribe(spec: ModelSpec, audio: Uint8Array, mime: string): Promise<{ text: string }> {
    const form = new FormData();
    form.append("model_id", spec.model || "scribe_v2");
    // Filename MUST carry a real extension — ElevenLabs detects the audio format from
    // it; an extensionless blob transcribes to empty. The app records AAC/m4a.
    const ext = mime.includes("mpeg") ? "mp3" : mime.includes("wav") ? "wav"
      : mime.includes("webm") ? "webm" : "m4a";
    form.append("file", new Blob([audio as BlobPart], { type: mime || "audio/mp4" }), `audio.${ext}`);
    // language_code is ISO-639-1/3 only (e.g. "en"); skip "multi"/BCP-47/empty so the
    // model auto-detects (the doctor can speak naturally).
    const lang = (spec.language ?? "").toLowerCase();
    if (/^[a-z]{2,3}$/.test(lang) && lang !== "mul") form.append("language_code", lang);
    const res = await fetchWithTimeout("https://api.elevenlabs.io/v1/speech-to-text", {
      method: "POST",
      headers: { "xi-api-key": this.apiKey },
      body: form,
    }, STT_TIMEOUT_MS);
    if (!res.ok) throw new Error(`ElevenLabs STT ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const data = await res.json();
    return { text: (data.text ?? "").trim() };
  }
}

// ---- ElevenLabs TTS (Flash / Turbo v2.5) ----------------------------------

export class ElevenLabsTtsProvider implements TtsProvider {
  readonly name = "elevenlabs" as const;
  constructor(private readonly apiKey: string) {}

  async synthesize(spec: ModelSpec, text: string): Promise<{ audio: Uint8Array; mime: string }> {
    const voice = spec.voice ?? "21m00Tcm4TlvDq8ikWAM";
    const outputFormat = spec.audioFormat && spec.audioFormat !== "mp3" ? spec.audioFormat : "mp3_44100_128";
    const res = await fetchWithTimeout(
      `https://api.elevenlabs.io/v1/text-to-speech/${voice}?output_format=${outputFormat}`,
      {
        method: "POST",
        headers: { "xi-api-key": this.apiKey, "Content-Type": "application/json", Accept: "audio/mpeg" },
        body: JSON.stringify({ text, model_id: spec.model || "eleven_flash_v2_5" }),
      }, TTS_TIMEOUT_MS,
    );
    if (!res.ok) throw new Error(`ElevenLabs TTS ${res.status}: ${(await res.text()).slice(0, 300)}`);
    const buf = new Uint8Array(await res.arrayBuffer());
    return { audio: buf, mime: "audio/mpeg" };
  }

  /** Streaming TTS over the ElevenLabs multi-context WebSocket. Each pushed
   *  sentence runs as its own context so several generate concurrently on ONE
   *  persistent connection; audio is returned as a complete per-sentence clip
   *  (in push order) via `onClip`, so the client's clip player is unchanged. */
  async openStream(spec: ModelSpec, onClip: (bytes: Uint8Array) => void): Promise<TtsStreamSession> {
    const voice = spec.voice ?? "21m00Tcm4TlvDq8ikWAM";
    const model = spec.model || "eleven_flash_v2_5";
    const outputFormat = spec.audioFormat && spec.audioFormat !== "mp3" ? spec.audioFormat : "mp3_44100_128";
    const url = `wss://api.elevenlabs.io/v1/text-to-speech/${voice}/multi-stream-input`
      + `?model_id=${encodeURIComponent(model)}&output_format=${encodeURIComponent(outputFormat)}`;
    const key = this.apiKey;
    const ws = new WebSocket(url);

    const order: string[] = [];
    const buf = new Map<string, { chunks: Uint8Array[]; done: boolean }>();
    let head = 0;
    let seq = 0;
    let closed = false;
    let resolveAll: () => void = () => {};
    const allDone = new Promise<void>((r) => { resolveAll = r; });

    // Emit finished contexts in push order (so clips stay in sentence order).
    const flushEmit = () => {
      while (head < order.length) {
        const entry = buf.get(order[head]);
        if (!entry || !entry.done) break;
        const total = entry.chunks.reduce((n, c) => n + c.length, 0);
        if (total > 0) {
          const out = new Uint8Array(total);
          let o = 0;
          for (const c of entry.chunks) { out.set(c, o); o += c.length; }
          onClip(out);
        }
        buf.delete(order[head]);
        head++;
      }
      if (closed && head >= order.length) resolveAll();
    };

    await new Promise<void>((resolve, reject) => {
      ws.onopen = () => resolve();
      ws.onerror = () => reject(new Error("ElevenLabs WS failed to open"));
    });

    ws.onmessage = (ev) => {
      try {
        const msg = JSON.parse(typeof ev.data === "string" ? ev.data : "") as {
          audio?: string; isFinal?: boolean; contextId?: string; context_id?: string;
        };
        const id = msg.contextId ?? msg.context_id;
        if (!id) return;
        const entry = buf.get(id);
        if (msg.audio && entry) entry.chunks.push(b64ToBytes(msg.audio));
        if (msg.isFinal && entry) { entry.done = true; flushEmit(); }
      } catch { /* ignore non-JSON frames */ }
    };
    ws.onclose = () => { closed = true; flushEmit(); resolveAll(); };

    return {
      push(text: string) {
        const id = `s${seq++}`;
        order.push(id);
        buf.set(id, { chunks: [], done: false });
        // Initialise this context with the sentence, then close it so it finalises.
        ws.send(JSON.stringify({
          text, context_id: id, xi_api_key: key,
          voice_settings: { stability: 0.5, similarity_boost: 0.8 },
        }));
        ws.send(JSON.stringify({ context_id: id, close_context: true }));
      },
      async finish() {
        closed = true;
        try { ws.send(JSON.stringify({ close_socket: true })); } catch { /* */ }
        // Wait for pending audio, with a guard so a stalled socket can't hang the turn.
        await Promise.race([allDone, new Promise<void>((r) => setTimeout(r, 10_000))]);
        try { ws.close(); } catch { /* */ }
      },
    };
  }
}
