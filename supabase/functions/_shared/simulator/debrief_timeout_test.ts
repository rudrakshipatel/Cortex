// Regression tests for FIX 3 (2026-12-15): the end-of-case clinical-reasoning
// call timed out at 15 s on ~5% of debriefs (9 of 193), silently dropping the
// reasoning assessment. Now: 30 s + one retry, a partial debrief when both
// fail, and a `complete_debrief` step that finishes it later.
//
//   deno test _shared/simulator/debrief_timeout_test.ts
//
// No network and no extra packages: a small fake clock replaces setTimeout, so
// "answers in 20 s" / "never answers" run instantly and deterministically.
import { ModelRouter, defaultRoleConfig, type ModelRequest, type ModelResponse, type ModelSpec, type TextModelProvider } from "./model_router.ts";
import { ClinicalReasoningAgent, REASONING_MAX_ATTEMPTS, REASONING_TIMEOUT_MS } from "./agents/clinical_reasoning_agent.ts";
import { Orchestrator } from "./orchestrator.ts";
import { SimulationEngine } from "./engine.ts";
import { CaseDrivenSystems, type CaseTruth } from "./deterministic.ts";
import { bootstrapPatientState } from "./runtime.ts";

// ---- tiny fake clock -------------------------------------------------------

const realSetTimeout = globalThis.setTimeout;
const realClearTimeout = globalThis.clearTimeout;

class FakeClock {
  now = 0;
  private seq = 0;
  private timers = new Map<number, { at: number; fn: () => void }>();
  install() {
    // deno-lint-ignore no-explicit-any
    (globalThis as any).setTimeout = (fn: () => void, ms = 0) => {
      const id = ++this.seq;
      this.timers.set(id, { at: this.now + Math.max(0, ms), fn });
      return id;
    };
    // deno-lint-ignore no-explicit-any
    (globalThis as any).clearTimeout = (id: number) => { this.timers.delete(id); };
  }
  uninstall() {
    globalThis.setTimeout = realSetTimeout;
    globalThis.clearTimeout = realClearTimeout;
  }
  /** Advance virtual time in small steps, letting promises settle in between. */
  async advance(ms: number, step = 250) {
    const end = this.now + ms;
    while (this.now < end) {
      this.now = Math.min(end, this.now + step);
      for (const [id, t] of [...this.timers].sort((a, b) => a[1].at - b[1].at)) {
        if (t.at <= this.now) { this.timers.delete(id); t.fn(); }
      }
      await new Promise((r) => realSetTimeout(r, 0));
    }
  }
}

/** Run `p` while advancing the fake clock until it settles (or `limit` ms pass). */
async function settle<T>(clock: FakeClock, p: Promise<T>, limit = 300_000): Promise<{ value?: T; error?: unknown; at: number }> {
  let done = false;
  let out: { value?: T; error?: unknown } = {};
  p.then((v) => { out = { value: v }; done = true; }, (e) => { out = { error: e }; done = true; });
  while (!done && clock.now < limit) await clock.advance(250);
  if (!done) throw new Error(`still pending after ${limit} ms of fake time`);
  return { ...out, at: clock.now };
}

// ---- mocked providers --------------------------------------------------------

const REASONING_JSON = {
  dimensions: {}, summary: "Sound reasoning.", strengths: ["Focused history"], correctiveFeedback: ["Consider PE earlier"],
};

/** clinical_reasoning answers after `reasoningDelayMs` (Infinity = never); every
 *  other role answers "{}" at once. Counts reasoning calls. */
class MockProvider implements TextModelProvider {
  readonly name = "gemini" as const;
  reasoningCalls = 0;
  constructor(public reasoningDelayMs: number) {}
  complete(_spec: ModelSpec, req: ModelRequest): Promise<ModelResponse> {
    const isReasoning = (req.system ?? "").includes("assessing a medical student's reasoning");
    if (!isReasoning) return Promise.resolve({ text: "{}", json: {} });
    this.reasoningCalls++;
    if (!Number.isFinite(this.reasoningDelayMs)) return new Promise(() => {}); // never answers
    return new Promise((resolve) =>
      setTimeout(() => resolve({ text: JSON.stringify(REASONING_JSON), json: REASONING_JSON }), this.reasoningDelayMs));
  }
}

function routerWith(p: MockProvider): ModelRouter {
  // Every role on the mocked "gemini" provider; no fallbacks.
  const cfg = defaultRoleConfig(() => undefined);
  for (const k of Object.keys(cfg) as (keyof typeof cfg)[]) cfg[k] = { ...cfg[k], provider: "gemini", fallback: undefined };
  return new ModelRouter(cfg, { text: { gemini: p }, stt: {}, tts: {} });
}

const reasoningReq = (): ModelRequest => ({
  system: "You are a senior clinical educator assessing a medical student's reasoning in a simulated encounter.",
  messages: [{ role: "user", content: "{}" }], json: true,
  timeoutMs: REASONING_TIMEOUT_MS, maxAttempts: REASONING_MAX_ATTEMPTS,
});

function assert(cond: unknown, msg: string): asserts cond { if (!cond) throw new Error(msg); }

// ---- router-level ------------------------------------------------------------

Deno.test("reasoning settings are 30 s with exactly one retry", () => {
  assert(REASONING_TIMEOUT_MS === 30_000, `timeout ${REASONING_TIMEOUT_MS}`);
  assert(REASONING_MAX_ATTEMPTS === 2, `attempts ${REASONING_MAX_ATTEMPTS}`);
});

Deno.test("a provider that answers in 20 s: the OLD 15 s limit failed, the new 30 s limit succeeds first time", async () => {
  const clock = new FakeClock(); clock.install();
  try {
    // Before the fix: 15 s deadline, no retry on timeout → fails.
    const old = new MockProvider(20_000);
    const before = await settle(clock, routerWith(old).run("clinical_reasoning", { ...reasoningReq(), timeoutMs: 15_000, maxAttempts: 1 }));
    assert(before.error && String(before.error).includes("timed out"), `expected a 15 s timeout, got ${before.error ?? "success"}`);

    // After the fix.
    clock.now = 0;
    const p = new MockProvider(20_000);
    const after = await settle(clock, routerWith(p).run("clinical_reasoning", reasoningReq()));
    assert(!after.error, `unexpected error: ${after.error}`);
    assert(p.reasoningCalls === 1, `expected 1 call, got ${p.reasoningCalls}`);
    assert(after.at >= 20_000 && after.at < 30_000, `answered at ${after.at} ms`);
  } finally { clock.uninstall(); }
});

Deno.test("a provider that never answers: tried twice (30 s each), then gives up", async () => {
  const clock = new FakeClock(); clock.install();
  try {
    const p = new MockProvider(Infinity);
    const r = await settle(clock, routerWith(p).run("clinical_reasoning", reasoningReq()));
    assert(r.error && String(r.error).includes("timed out"), `expected a timeout, got ${r.error ?? "success"}`);
    assert(p.reasoningCalls === 2, `expected 2 attempts, got ${p.reasoningCalls}`);
    assert(r.at >= 60_000 && r.at < 62_000, `gave up at ${r.at} ms (expected ~60 s + backoff)`);
  } finally { clock.uninstall(); }
});

Deno.test("roles without a deadline keep their old behaviour (no router timeout)", async () => {
  const clock = new FakeClock(); clock.install();
  try {
    const p = new MockProvider(20_000);
    // Same slow provider, but the request sets no timeoutMs → the router waits.
    const r = await settle(clock, routerWith(p).run("clinical_reasoning", { ...reasoningReq(), timeoutMs: undefined, maxAttempts: undefined }));
    assert(!r.error, `unexpected error: ${r.error}`);
  } finally { clock.uninstall(); }
});

// ---- end-to-end through the Orchestrator -----------------------------------

function buildOrchestrator(p: MockProvider) {
  const router = routerWith(p);
  const vitals = { hr: 88, sbp: 128, dbp: 78, rr: 16, spo2: 97, tempC: 37 };
  // Smallest valid case: no authored history/exam/tests, stable physiology.
  const truth: CaseTruth = {
    history: {}, examBySystem: {}, investigations: {},
    physiology: { baseline: vitals, deteriorated: vitals },
    pharmacology: { rules: [] },
    correctDiagnosis: "Test diagnosis",
  };
  const state = bootstrapPatientState("enc-test", "case-test", { patient: { name: "Test", age: 50, sex: "female" } }, truth);
  const engine = new SimulationEngine({ state, truth, systems: new CaseDrivenSystems(), router });
  // deno-lint-ignore no-explicit-any
  const orch = new Orchestrator({ engine, router, rubric: {} as any });
  return { orch, engine };
}

Deno.test("reasoning never answers → debrief saved PARTIAL; completed later once the model answers", async () => {
  const clock = new FakeClock(); clock.install();
  try {
    const p = new MockProvider(Infinity);
    const { orch, engine } = buildOrchestrator(p);
    const first = await settle(clock, orch.end());
    assert(!first.error, `end() threw: ${first.error}`);
    assert(first.value!.evaluation, "the deterministic scorecard must always come back");
    assert(first.value!.reasoning === undefined, "reasoning should be missing");
    assert(JSON.stringify(first.value!.pending) === '["clinical_reasoning"]', `pending ${JSON.stringify(first.value!.pending)}`);
    assert(engine.debriefPending()[0] === "clinical_reasoning", "pending must be recorded in the encounter");

    // Later: the model is back (answers in 20 s) → the debrief is completed.
    p.reasoningDelayMs = 20_000;
    const later = await settle(clock, orch.completeDebrief());
    assert(!later.error, `completeDebrief() threw: ${later.error}`);
    assert(later.value && later.value.reasoning, "reasoning should now be present");
    assert(later.value!.pending.length === 0, `still pending: ${later.value!.pending}`);
    assert(engine.debriefPending().length === 0, "nothing should be pending any more");

    // Nothing left to complete → null (no extra model calls).
    const calls = p.reasoningCalls;
    const again = await settle(clock, orch.completeDebrief());
    assert(again.value === null && p.reasoningCalls === calls, "a complete debrief must not be re-run");
  } finally { clock.uninstall(); }
});

Deno.test("reasoning answers in 20 s → full debrief straight away, nothing pending", async () => {
  const clock = new FakeClock(); clock.install();
  try {
    const p = new MockProvider(20_000);
    const { orch, engine } = buildOrchestrator(p);
    const r = await settle(clock, orch.end());
    assert(!r.error, `end() threw: ${r.error}`);
    assert(r.value!.reasoning, "reasoning should be present");
    assert(r.value!.pending.length === 0, `pending ${r.value!.pending}`);
    assert(engine.debriefPending().length === 0, "nothing pending");
  } finally { clock.uninstall(); }
});

// Keep the import used even if the agent's API changes shape.
void ClinicalReasoningAgent;
