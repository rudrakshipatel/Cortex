// FIX 3 regression test through the REAL Gemini provider (providers.ts) with a
// faked network, so the old 15 s AbortController timeout runs exactly as it did
// in production. Uses only APIs that existed before the fix, so it also runs
// against the old code — where it FAILS (reasoning missing after one 15 s try).
//
//   deno test --no-check _shared/simulator/debrief_network_test.ts
import { ModelRouter, defaultRoleConfig } from "./model_router.ts";
import { GeminiTextProvider } from "./providers.ts";
import { Orchestrator } from "./orchestrator.ts";
import { SimulationEngine } from "./engine.ts";
import { CaseDrivenSystems, type CaseTruth } from "./deterministic.ts";
import { bootstrapPatientState } from "./runtime.ts";

const realSetTimeout = globalThis.setTimeout;
const realClearTimeout = globalThis.clearTimeout;
const realFetch = globalThis.fetch;

/** Fake clock: virtual setTimeout so 20 s of network delay runs instantly. */
class FakeClock {
  now = 0;
  private seq = 0;
  private timers = new Map<number, { at: number; fn: () => void }>();
  install() {
    // deno-lint-ignore no-explicit-any
    (globalThis as any).setTimeout = (fn: () => void, ms = 0) => {
      const id = ++this.seq; this.timers.set(id, { at: this.now + Math.max(0, ms), fn }); return id;
    };
    // deno-lint-ignore no-explicit-any
    (globalThis as any).clearTimeout = (id: number) => { this.timers.delete(id); };
  }
  uninstall() { globalThis.setTimeout = realSetTimeout; globalThis.clearTimeout = realClearTimeout; }
  async run<T>(p: Promise<T>, limit = 300_000): Promise<T> {
    let done = false, val: T | undefined, err: unknown;
    p.then((v) => { val = v; done = true; }, (e) => { err = e; done = true; });
    while (!done && this.now < limit) {
      this.now += 250;
      for (const [id, t] of [...this.timers].sort((a, b) => a[1].at - b[1].at)) {
        if (t.at <= this.now) { this.timers.delete(id); t.fn(); }
      }
      await new Promise((r) => realSetTimeout(r, 0));
    }
    if (!done) throw new Error("still pending");
    if (err) throw err;
    return val as T;
  }
}

const REASONING = { dimensions: {}, summary: "Sound reasoning.", strengths: ["Focused history"], correctiveFeedback: [] };

/** Fake Gemini endpoint: the clinical-reasoning request answers after
 *  `reasoningMs` (honouring the abort signal, like real fetch); others at once. */
function fakeGemini(reasoningMs: number, counter: { reasoning: number }) {
  return (_url: string | URL | Request, init?: RequestInit): Promise<Response> => {
    const body = String(init?.body ?? "");
    const isReasoning = body.includes("assessing a medical student");
    const answer = (obj: unknown) => new Response(JSON.stringify({
      candidates: [{ content: { parts: [{ text: JSON.stringify(obj) }] } }],
      usageMetadata: { promptTokenCount: 10, candidatesTokenCount: 10 },
    }), { status: 200, headers: { "content-type": "application/json" } });
    if (!isReasoning) return Promise.resolve(answer({}));
    counter.reasoning++;
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => resolve(answer(REASONING)), reasoningMs);
      init?.signal?.addEventListener("abort", () => {
        clearTimeout(t);
        reject(new DOMException("The signal has been aborted", "AbortError"));
      });
    });
  };
}

function build() {
  const cfg = defaultRoleConfig(() => undefined);
  for (const k of Object.keys(cfg) as (keyof typeof cfg)[]) cfg[k] = { ...cfg[k], provider: "gemini", fallback: undefined };
  const router = new ModelRouter(cfg, { text: { gemini: new GeminiTextProvider("test-key") }, stt: {}, tts: {} });
  const vitals = { hr: 88, sbp: 128, dbp: 78, rr: 16, spo2: 97, tempC: 37 };
  const truth: CaseTruth = {
    history: {}, examBySystem: {}, investigations: {},
    physiology: { baseline: vitals, deteriorated: vitals },
    pharmacology: { rules: [] }, correctDiagnosis: "Test diagnosis",
  };
  const state = bootstrapPatientState("enc-test", "case-test", { patient: { name: "Test", age: 50, sex: "female" } }, truth);
  const engine = new SimulationEngine({ state, truth, systems: new CaseDrivenSystems(), router });
  // deno-lint-ignore no-explicit-any
  return new Orchestrator({ engine, router, rubric: {} as any });
}

Deno.test("debrief: clinical reasoning that takes 20 s on the network is NOT lost", async () => {
  const clock = new FakeClock(); clock.install();
  const counter = { reasoning: 0 };
  // deno-lint-ignore no-explicit-any
  (globalThis as any).fetch = fakeGemini(20_000, counter);
  try {
    const report = await clock.run(build().end());
    if (!report.reasoning) {
      throw new Error(`reasoning missing from the debrief after ${counter.reasoning} attempt(s) ` +
        `(${clock.now / 1000}s) — the 15 s network timeout dropped it`);
    }
    if (counter.reasoning !== 1) throw new Error(`expected 1 network call, got ${counter.reasoning}`);
  } finally {
    globalThis.fetch = realFetch;
    clock.uninstall();
  }
});
