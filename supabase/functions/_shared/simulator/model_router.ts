// =============================================================================
// Cortex Simulation Engine — Model Router / Model Abstraction Layer
//
// Agents ask for a ROLE ("clinical_reasoning"), never a model. The router maps
// roles → ModelSpec → a provider adapter. Swapping a model (or provider) for a
// role is a one-line config change; agents don't change. Deterministic clinical
// systems (exam, investigations, physiology, pharmacology) are intentionally NOT
// roles here — they never touch an LLM.
//
// Requirements served: cheaper models for high-volume roles, stronger models
// only where reasoning is needed, structured-JSON outputs, and pluggable future
// models. Every call is reported to `onCall` so the engine can log it.
// =============================================================================

export type ModelRole =
  | "patient_conversation"  // high-volume  → Gemini Flash-class
  | "nlu"                   // cheap request interpretation → Gemini Flash-class
  | "investigation"         // infer investigation results from scenario+guidelines → Gemini Flash-class
  | "clinical_reasoning"    // reasoning    → GPT-5 mini
  | "bias_analysis"         // reasoning    → GPT-5 mini
  | "clinical_tutor"        // teaching     → Claude Sonnet 5 / GPT-5
  | "evaluation"            // debrief      → GPT-5 mini
  | "case_authoring"        // admin: brief → full case JSON → Gemini Flash-class
  | "stt"                   // speech→text  → dedicated STT
  | "tts";                  // text→speech  → dedicated TTS

export type Provider = "openai" | "gemini" | "anthropic" | "deepgram" | "elevenlabs";

export interface ModelSpec {
  provider: Provider;
  model: string;
  temperature?: number;
  maxTokens?: number;
  /** For STT/TTS: voice / format / language hints. */
  voice?: string;
  audioFormat?: string;
  language?: string;
  /** Gemini only: cap "thinking" tokens (0 disables it → much lower latency). */
  thinkingBudget?: number;
  /** Stronger model to retry with if the primary call fails (text roles only). */
  fallback?: ModelSpec;
}

export type RoleConfig = Record<ModelRole, ModelSpec>;

// ---- Text generation contract ---------------------------------------------

export interface ChatMessage {
  role: "system" | "user" | "assistant";
  content: string;
}

export interface ModelRequest {
  system?: string;
  messages: ChatMessage[];
  /** Ask the provider for a strict JSON object response. */
  json?: boolean;
  temperature?: number;
  maxTokens?: number;
  /** Per-call deadline in ms, enforced by the router for ANY provider. A call
   *  that runs past it fails with "model call timed out", which counts as a
   *  transient error (so it is retried up to `maxAttempts`). Unset = the
   *  provider's own network timeout (15 s, 45 s for long outputs), as before. */
  timeoutMs?: number;
  /** Aborts the provider HTTP request (set by the router's deadline). */
  signal?: AbortSignal;
  /** Attempts on a transient failure, including the first. Default 3. */
  maxAttempts?: number;
}

export interface ModelUsage {
  inputTokens?: number;
  outputTokens?: number;
  /** TTS: characters synthesized (billing unit for ElevenLabs). */
  chars?: number;
  /** STT: seconds of audio transcribed (estimated from size when not reported). */
  audioSeconds?: number;
}

export interface ModelResponse {
  text: string;
  /** Parsed JSON when `json` was requested and parsing succeeded. */
  json?: unknown;
  usage?: ModelUsage;
}

export interface TextModelProvider {
  readonly name: Provider;
  complete(spec: ModelSpec, req: ModelRequest): Promise<ModelResponse>;
  /** Optional streaming completion — providers that support it yield deltas. */
  streamComplete?(spec: ModelSpec, req: ModelRequest, onDelta: (t: string) => void): Promise<ModelResponse>;
}

// ---- Speech contracts ------------------------------------------------------

export interface SttProvider {
  readonly name: Provider;
  transcribe(spec: ModelSpec, audio: Uint8Array, mime: string): Promise<{ text: string }>;
}

/** A live TTS session: push sentences as they're produced; each is synthesized
 *  and returned (in push order) as one complete audio clip via the `onClip`
 *  callback given to `openStream`. Used for streaming providers (ElevenLabs WS). */
export interface TtsStreamSession {
  push(text: string): void;
  finish(): Promise<void>;   // flush remaining, wait for all audio, close
}

export interface TtsProvider {
  readonly name: Provider;
  synthesize(spec: ModelSpec, text: string): Promise<{ audio: Uint8Array; mime: string }>;
  /** Optional low-latency streaming session (one persistent connection per turn). */
  openStream?(spec: ModelSpec, onClip: (bytes: Uint8Array) => void): Promise<TtsStreamSession>;
}

export interface ProviderRegistry {
  text: Partial<Record<Provider, TextModelProvider>>;
  stt: Partial<Record<Provider, SttProvider>>;
  tts: Partial<Record<Provider, TtsProvider>>;
}

// ---- Call telemetry --------------------------------------------------------

export interface ModelCallLog {
  role: ModelRole;
  spec: ModelSpec;
  ok: boolean;
  latencyMs: number;
  usage?: ModelUsage;
  error?: string;
}

// ---- Router ----------------------------------------------------------------

export class ModelRouter {
  constructor(
    private readonly config: RoleConfig,
    private readonly providers: ProviderRegistry,
    private readonly onCall?: (log: ModelCallLog) => void,
  ) {}

  /** The model bound to a role — exposed so callers can log/telemeter it. */
  spec(role: ModelRole): ModelSpec {
    return this.config[role];
  }

  /** Text/JSON roles. Throws if the role's provider isn't registered. If the
   *  role defines a `fallback` model, a failed primary call is retried once on
   *  the fallback (used to escalate the tutor/mentor to a stronger model when the
   *  default can't complete the request). */
  async run(role: ModelRole, req: ModelRequest): Promise<ModelResponse> {
    const spec = this.config[role];
    try {
      return await this.callWithRetry(role, spec, req);
    } catch (e) {
      if (spec.fallback) {
        try {
          return await this.callWithRetry(role, spec.fallback, req);
        } catch (e2) {
          throw new Error(`primary(${spec.model}): ${e}  |  fallback(${spec.fallback.model}): ${e2}`);
        }
      }
      throw e;
    }
  }

  /** Streaming run for a role: yields text deltas via `onDelta` as they arrive.
   *  Falls back to a single complete() (onDelta once with the whole text) for
   *  providers without streaming. Same output as run(), just delivered live. */
  async runStreaming(role: ModelRole, req: ModelRequest, onDelta: (t: string) => void): Promise<ModelResponse> {
    const spec = this.config[role];
    const provider = this.providers.text[spec.provider];
    if (!provider) throw new Error(`No text provider registered for "${spec.provider}" (role ${role})`);
    const started = Date.now();
    try {
      let res: ModelResponse;
      if (provider.streamComplete) {
        try {
          res = await provider.streamComplete(spec, req, onDelta);
        } catch (streamErr) {
          // Streaming failed → fall back to a normal completion so the patient
          // STILL answers correctly (we just lose the early-audio head-start).
          console.error("streamComplete failed, falling back to complete()", String(streamErr));
          res = await provider.complete(spec, req);
          onDelta(res.text);
        }
      } else {
        res = await provider.complete(spec, req);
        onDelta(res.text);
      }
      this.onCall?.({ role, spec, ok: true, latencyMs: Date.now() - started, usage: res.usage });
      return res;
    } catch (e) {
      this.onCall?.({ role, spec, ok: false, latencyMs: Date.now() - started, error: String(e) });
      throw e;
    }
  }

  /** Call a model, retrying a few times on TRANSIENT failures (rate limits /
   *  overload / timeouts) with a short backoff. Free-tier providers (e.g. Gemini)
   *  routinely 429 under back-to-back turns; one retry usually clears it. */
  private async callWithRetry(role: ModelRole, spec: ModelSpec, req: ModelRequest): Promise<ModelResponse> {
    const maxAttempts = Math.max(1, req.maxAttempts ?? 3);
    let lastErr: unknown;
    for (let attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        return await this.callText(role, spec, req);
      } catch (e) {
        lastErr = e;
        // Never retry a quota/billing refusal (it won't clear in 400 ms and each
        // retry is another billable attempt). A deadline timeout IS retried, but
        // only because callText aborts the timed-out request first — a retry never
        // runs alongside the request it replaces.
        if (attempt === maxAttempts - 1 || !isTransientError(e) || isQuotaError(e)) throw e;
        await new Promise((r) => setTimeout(r, 400 * (attempt + 1) + Math.floor(Math.random() * 250)));
      }
    }
    throw lastErr;
  }

  private async callText(role: ModelRole, spec: ModelSpec, req: ModelRequest): Promise<ModelResponse> {
    const provider = this.providers.text[spec.provider];
    if (!provider) throw new Error(`No text provider registered for "${spec.provider}" (role ${role})`);
    const started = Date.now();
    try {
      let res: ModelResponse;
      if (req.timeoutMs) {
        // On the deadline, ABORT the in-flight HTTP request (providers honour
        // req.signal) so nothing keeps running — or billing — in the background.
        const ctrl = new AbortController();
        res = await withDeadline(provider.complete(spec, { ...req, signal: ctrl.signal }), req.timeoutMs,
                                 () => ctrl.abort(new Error("deadline")));
      } else {
        res = await provider.complete(spec, req);
      }
      this.onCall?.({ role, spec, ok: true, latencyMs: Date.now() - started, usage: res.usage });
      return res;
    } catch (e) {
      this.onCall?.({ role, spec, ok: false, latencyMs: Date.now() - started, error: String(e) });
      throw e;
    }
  }

  async transcribe(audio: Uint8Array, mime: string): Promise<{ text: string }> {
    const spec = this.config.stt;
    // Primary STT, with a one-shot fallback to spec.fallback when the primary THROWS
    // *or returns empty text*. ElevenLabs Scribe occasionally yields an empty
    // transcript for a clip Deepgram reads fine, so the fallback guarantees the
    // patient never goes silent just because one STT provider missed.
    const attempt = async (s: ModelSpec): Promise<{ text: string }> => {
      const provider = this.providers.stt[s.provider];
      if (!provider) throw new Error(`No STT provider registered for "${s.provider}"`);
      const started = Date.now();
      try {
        const r = await provider.transcribe(s, audio, mime);
        this.onCall?.({ role: "stt", spec: s, ok: true, latencyMs: Date.now() - started,
                        usage: { audioSeconds: estimateAudioSeconds(audio.byteLength, mime) } });
        return r;
      } catch (e) {
        this.onCall?.({ role: "stt", spec: s, ok: false, latencyMs: Date.now() - started, error: String(e) });
        throw e;
      }
    };
    try {
      const r = await attempt(spec);
      if (r.text.trim() || !spec.fallback) return r;
      // Empty transcript → try the fallback provider before giving up.
      try { const f = await attempt(spec.fallback); return f.text.trim() ? f : r; } catch { return r; }
    } catch (e) {
      if (spec.fallback) { try { return await attempt(spec.fallback); } catch { /* fall through */ } }
      throw e;
    }
  }

  /** Open a streaming TTS session if the configured provider supports it (e.g.
   *  ElevenLabs WebSocket); returns null so the caller falls back to per-clip
   *  `synthesize`. Never throws — a failed open just yields null. */
  async openTtsStream(onClip: (bytes: Uint8Array) => void): Promise<TtsStreamSession | null> {
    const spec = this.config.tts;
    const provider = this.providers.tts[spec.provider];
    if (!provider?.openStream) return null;
    let inner: TtsStreamSession;
    try { inner = await provider.openStream(spec, onClip); }
    catch { return null; }
    // Count the characters pushed so the session is metered like `synthesize`.
    let chars = 0;
    const started = Date.now();
    return {
      push: (text: string) => { chars += text.length; inner.push(text); },
      finish: async () => {
        try { await inner.finish(); }
        finally { this.onCall?.({ role: "tts", spec, ok: true, latencyMs: Date.now() - started, usage: { chars } }); }
      },
    };
  }

  async synthesize(text: string): Promise<{ audio: Uint8Array; mime: string }> {
    const spec = this.config.tts;
    const provider = this.providers.tts[spec.provider];
    if (!provider) throw new Error(`No TTS provider registered for "${spec.provider}"`);
    const started = Date.now();
    try {
      const r = await provider.synthesize(spec, text);
      this.onCall?.({ role: "tts", spec, ok: true, latencyMs: Date.now() - started, usage: { chars: text.length } });
      return r;
    } catch (e) {
      this.onCall?.({ role: "tts", spec, ok: false, latencyMs: Date.now() - started, error: String(e) });
      throw e;
    }
  }
}

/** Rough audio duration from its byte size, for STT metering when the provider
 *  doesn't report it. Typical encodings: 16 kHz 16-bit PCM WAV ≈ 32 kB/s;
 *  AAC/M4A voice ≈ 8 kB/s; Opus/WebM voice ≈ 4 kB/s. Errs on the high side. */
export function estimateAudioSeconds(bytes: number, mime: string): number {
  const m = (mime || "").toLowerCase();
  const bytesPerSec = m.includes("wav") || m.includes("pcm") || m.includes("x-raw") ? 32000
    : m.includes("webm") || m.includes("ogg") || m.includes("opus") ? 4000
    : 8000;
  return Math.max(0, bytes / bytesPerSec);
}

// ---- Default role→model strategy (env-overridable) -------------------------
//
// Model ids are read from env so you can retarget any role without a code change
// (and so a model your account can't yet access is a one-line fix). The provider
// per role follows the prompt's strategy.

/** Whether a model error looks transient (worth a retry) rather than fatal. */
/** Resolve with `p`, or reject with "model call timed out after N ms" once the
 *  deadline passes. `onTimeout` aborts the underlying request (callText passes
 *  an AbortController); the provider's own network timeout is a backstop. */
export function withDeadline<T>(p: Promise<T>, ms: number, onTimeout?: () => void): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const deadline = new Promise<never>((_, reject) => {
    timer = setTimeout(() => { try { onTimeout?.(); } catch { /* ignore */ } reject(new Error(`model call timed out after ${ms}ms`)); }, ms);
  });
  return Promise.race([p, deadline]).finally(() => clearTimeout(timer));
}

/** Provider refused for quota / billing reasons (e.g. Gemini 429 RESOURCE_EXHAUSTED
 *  with a quota message, OpenAI `insufficient_quota`, ElevenLabs `quota_exceeded`).
 *  These are NOT retried — retrying burns more requests and never succeeds. */
export function isQuotaError(e: unknown): boolean {
  const s = String((e as { message?: string })?.message ?? e).toLowerCase();
  return s.includes("quota") || s.includes("resource_exhausted") || s.includes("insufficient_quota")
    || s.includes("billing") || s.includes("credit balance");
}

/** Our own router deadline fired (see withDeadline). */
export function isDeadlineError(e: unknown): boolean {
  return String((e as { message?: string })?.message ?? e).includes("model call timed out after");
}

export function isTransientError(e: unknown): boolean {
  const s = String((e as { message?: string })?.message ?? e).toLowerCase();
  return /(^|[^0-9])(429|500|502|503|504)([^0-9]|$)/.test(s)
    || s.includes("rate")
    || s.includes("quota")
    || s.includes("overload")
    || s.includes("unavailable")
    || s.includes("timeout")
    || s.includes("timed out")
    || s.includes("temporarily")
    || s.includes("econnreset")
    || s.includes("network");
}

export function defaultRoleConfig(env: (k: string) => string | undefined): RoleConfig {
  const g = (k: string, d: string) => env(k) ?? d;
  // Output-token caps per role (cost safety net). Each default leaves at least 2x
  // headroom over a long normal reply for that role (a patient answer is a few
  // sentences; clinical reasoning is a multi-section report), so normal replies
  // are never truncated. Override with SIM_MAX_OUT_<ROLE>.
  const envInt = (k: string, d: number) => { const n = Number(env(k)); return Number.isFinite(n) && n > 0 ? Math.floor(n) : d; };
  const p = (k: string, d: Provider): Provider => (env(k) as Provider) ?? d;
  // Provider per role is env-overridable too (e.g. no Anthropic key → point the
  // tutor at OpenAI with SIM_TUTOR_PROVIDER=openai + SIM_MODEL_TUTOR=gpt-5).
  return {
    patient_conversation: { provider: p("SIM_CONVERSATION_PROVIDER", "gemini"), model: g("SIM_MODEL_CONVERSATION", "gemini-2.5-flash"), temperature: 0.7, thinkingBudget: 0, maxTokens: envInt("SIM_MAX_OUT_PATIENT_CONVERSATION", 1024) },
    nlu:                  { provider: p("SIM_NLU_PROVIDER", "gemini"), model: g("SIM_MODEL_NLU", "gemini-2.5-flash"), temperature: 0, thinkingBudget: 0, maxTokens: envInt("SIM_MAX_OUT_NLU", 512) },
    // Investigation Result Engine: infer a concise, case-consistent result from
    // the scenario + guidelines. Low temperature for clinical consistency; thinking
    // off for latency. Gemini-only, like the rest of the sim.
    investigation:        { provider: p("SIM_INVESTIGATION_PROVIDER", "gemini"), model: g("SIM_MODEL_INVESTIGATION", "gemini-2.5-flash"), temperature: 0.2, thinkingBudget: 0, maxTokens: envInt("SIM_MAX_OUT_INVESTIGATION", 2048) },
    // Reasoning / bias / evaluation / tutor default to Gemini Flash (fast, reliable,
    // free tier) with thinking off for low latency. Override per role via env.
    clinical_reasoning:   { provider: p("SIM_REASONING_PROVIDER", "gemini"), model: g("SIM_MODEL_REASONING", "gemini-2.5-flash"), temperature: 0.2, thinkingBudget: 0, maxTokens: envInt("SIM_MAX_OUT_CLINICAL_REASONING", 8192) },
    bias_analysis:        { provider: p("SIM_BIAS_PROVIDER", "gemini"), model: g("SIM_MODEL_BIAS", "gemini-2.5-flash"), temperature: 0.2, thinkingBudget: 0, maxTokens: envInt("SIM_MAX_OUT_BIAS_ANALYSIS", 4096) },
    clinical_tutor:       { provider: p("SIM_TUTOR_PROVIDER", "gemini"), model: g("SIM_MODEL_TUTOR", "gemini-2.5-flash"), temperature: 0.4, thinkingBudget: 0, maxTokens: envInt("SIM_MAX_OUT_CLINICAL_TUTOR", 4096),
                            fallback: { provider: p("SIM_TUTOR_FALLBACK_PROVIDER", "openai"), model: g("SIM_TUTOR_FALLBACK_MODEL", "gpt-4o-mini"), temperature: 0.4 } },
    evaluation:           { provider: p("SIM_EVAL_PROVIDER", "gemini"), model: g("SIM_MODEL_EVAL", "gemini-2.5-flash"), temperature: 0.2, thinkingBudget: 0, maxTokens: envInt("SIM_MAX_OUT_EVALUATION", 4096) },
    case_authoring:       { provider: p("SIM_AUTHOR_PROVIDER", "gemini"), model: g("SIM_MODEL_AUTHOR", "gemini-2.5-flash"), temperature: 0.5, maxTokens: 16384 },
    // Voice pipeline: cascade (Deepgram Nova-3 STT → Gemini 2.5 Flash → ElevenLabs
    // Flash v2.5 TTS) — the proven fast setup. Deepgram STT is ~0.3s vs ElevenLabs
    // Scribe ~1.7s, so STT stays on Deepgram for low "thinking" latency. Override via
    // SIM_STT_PROVIDER / SIM_MODEL_STT; SIM_STT_LANGUAGE="en" pins English.
    stt:                  { provider: p("SIM_STT_PROVIDER", "deepgram"), model: g("SIM_MODEL_STT", "nova-3"), language: g("SIM_STT_LANGUAGE", "multi") },
    // TTS: ElevenLabs Flash v2.5. SIM_TTS_VOICE (or the SIM_TTS_VOICES_* pools) picks
    // the voice id; needs a funded ElevenLabs plan with API voices.
    tts:                  { provider: p("SIM_TTS_PROVIDER", "elevenlabs"), model: g("SIM_MODEL_TTS", "eleven_flash_v2_5"), voice: g("SIM_TTS_VOICE", "21m00Tcm4TlvDq8ikWAM"), audioFormat: "mp3" },
  };
}
