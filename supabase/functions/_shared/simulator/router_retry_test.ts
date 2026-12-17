// Phase 1 · item 4: no retries on quota-exceeded; a timed-out request is ABORTED
// before any retry (never two copies running); transient errors still retried.
//   deno test --no-check _shared/simulator/router_retry_test.ts
import { ModelRouter, defaultRoleConfig, isQuotaError, type ModelRequest, type ModelResponse, type ModelSpec, type TextModelProvider } from "./model_router.ts";

function assert(c: unknown, m: string): asserts c { if (!c) throw new Error(m); }

class Scripted implements TextModelProvider {
  readonly name = "gemini" as const;
  calls = 0; aborted = 0; maxTokensSeen: (number | undefined)[] = [];
  constructor(private script: ((req: ModelRequest) => Promise<ModelResponse>)[]) {}
  complete(spec: ModelSpec, req: ModelRequest): Promise<ModelResponse> {
    this.maxTokensSeen.push(req.maxTokens ?? spec.maxTokens);
    req.signal?.addEventListener("abort", () => this.aborted++);
    const f = this.script[Math.min(this.calls++, this.script.length - 1)];
    return f(req);
  }
}
const router = (p: Scripted) => {
  const cfg = defaultRoleConfig(() => undefined);
  for (const k of Object.keys(cfg) as (keyof typeof cfg)[]) cfg[k] = { ...cfg[k], provider: "gemini", fallback: undefined };
  return new ModelRouter(cfg, { text: { gemini: p }, stt: {}, tts: {} });
};
const ok = () => Promise.resolve({ text: "{}", json: {} });
const req: ModelRequest = { messages: [{ role: "user", content: "x" }] };

Deno.test("quota exceeded (Gemini RESOURCE_EXHAUSTED) is NOT retried", async () => {
  const p = new Scripted([() => Promise.reject(new Error("Gemini 429: RESOURCE_EXHAUSTED You exceeded your current quota")), ok]);
  let err: unknown; try { await router(p).run("patient_conversation", req); } catch (e) { err = e; }
  assert(err && p.calls === 1, `calls ${p.calls}`);
  assert(isQuotaError(new Error("OpenAI 429 insufficient_quota")), "openai quota detected");
});

Deno.test("transient 503 is still retried", async () => {
  const p = new Scripted([() => Promise.reject(new Error("Gemini 503: overloaded")), ok]);
  await router(p).run("patient_conversation", req);
  assert(p.calls === 2, `calls ${p.calls}`);
});

Deno.test("deadline: the timed-out request is aborted BEFORE the retry starts", async () => {
  let abortedBeforeRetry = false;
  const p = new Scripted([
    () => new Promise(() => {}),                                   // hangs
    () => { abortedBeforeRetry = p.aborted === 1; return ok(); },
  ]);
  await router(p).run("clinical_reasoning", { ...req, timeoutMs: 30, maxAttempts: 2 });
  assert(p.calls === 2 && abortedBeforeRetry, `calls ${p.calls}, aborted first: ${abortedBeforeRetry}`);
});

Deno.test("every live text role has an output-token cap with 2x headroom over a long normal reply", () => {
  const cfg = defaultRoleConfig(() => undefined);
  // Generic representative sizes (tokens) of a LONG but normal reply per role —
  // test values, not measurements. Each default cap must be at least twice this.
  const longReply: Record<string, number> = { patient_conversation: 300, investigation: 800, clinical_tutor: 2000,
    bias_analysis: 1500, evaluation: 2000, clinical_reasoning: 4000, nlu: 100 };
  for (const [role, size] of Object.entries(longReply)) {
    const cap = (cfg as Record<string, { maxTokens?: number }>)[role].maxTokens;
    assert(cap && cap >= 2 * size, `${role}: cap ${cap} vs long reply ${size}`);
  }
  assert(defaultRoleConfig((k) => k === "SIM_MAX_OUT_NLU" ? "64" : undefined).nlu.maxTokens === 64, "env override");
  assert(cfg.case_authoring.maxTokens === 16384, "authoring unchanged");
});

Deno.test("an explicit per-request maxTokens still wins over the role cap", async () => {
  const p = new Scripted([ok]);
  await router(p).run("clinical_tutor", { ...req, maxTokens: 777 });
  assert(p.maxTokensSeen[0] === 777, `saw ${p.maxTokensSeen[0]}`);
});
