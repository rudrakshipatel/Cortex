// Phase 1 · item 2 regression: persist() used to EMPTY the shared modelCalls array
// (splice) before the edge function priced it, so Gemini calls were never charged.
// Also covers batch investigations (Phase 2 · 6B) and store concurrency (Phase 2 · 5).
//   deno test --no-check _shared/simulator/metering_test.ts
// deno-lint-ignore-file no-explicit-any
import { ModelRouter, defaultRoleConfig, type ModelRequest, type ModelResponse, type ModelSpec, type TextModelProvider, type ModelCallLog } from "./model_router.ts";
import { Orchestrator } from "./orchestrator.ts";
import { SimulationEngine } from "./engine.ts";
import { CaseDrivenSystems, type CaseTruth } from "./deterministic.ts";
import { bootstrapPatientState, SupabaseSimStore, StateConflictError } from "./runtime.ts";
import { spendFromCalls } from "../credits.ts";
import { FakeSupabase } from "../testing/fake_supabase.ts";
import type { SimStore } from "./store.ts";

function assert(c: unknown, m: string): asserts c { if (!c) throw new Error(m); }

class Provider implements TextModelProvider {
  readonly name = "gemini" as const;
  inFlight = 0; maxInFlight = 0; order: string[] = [];
  constructor(private delayMs = 0) {}
  async complete(_s: ModelSpec, req: ModelRequest): Promise<ModelResponse> {
    this.inFlight++; this.maxInFlight = Math.max(this.maxInFlight, this.inFlight);
    const user = req.messages.map((m) => m.content).join(" ");
    const m = user.match(/"key"\s*:\s*"([^"]+)"/) ?? user.match(/requested[^:]*:\s*"?([a-z0-9 _-]+)/i);
    if (m) this.order.push(m[1]);
    await new Promise((r) => setTimeout(r, this.delayMs));
    this.inFlight--;
    const json = { reply: "I have had chest pain since this morning.", name: "Test", result: "Within normal limits", abnormal: false };
    return { text: JSON.stringify(json), json, usage: { inputTokens: 1000, outputTokens: 50 } };
  }
}

class MemStore implements SimStore {
  saved = 0; events = 0; recorded: Record<string, unknown>[] = []; failTelemetry = false;
  async loadCase() { return null; }
  async loadState() { return null; }
  async saveState() { this.saved++; }
  async appendEvents(_e: string, ev: unknown[]) { this.events += ev.length; }
  async recordModelCalls(_e: string, logs: Record<string, unknown>[]) {
    if (this.failTelemetry) throw new Error("db down");
    this.recorded.push(...logs);
  }
}

function build(p: Provider, store?: SimStore) {
  const cfg = defaultRoleConfig(() => undefined);
  for (const k of Object.keys(cfg) as (keyof typeof cfg)[]) cfg[k] = { ...cfg[k], provider: "gemini", fallback: undefined };
  const modelCalls: ModelCallLog[] = [];
  const router = new ModelRouter(cfg, { text: { gemini: p }, stt: {}, tts: {} }, (l) => modelCalls.push(l));
  const vitals = { hr: 88, sbp: 128, dbp: 78, rr: 16, spo2: 97, tempC: 37 };
  const truth: CaseTruth = {
    history: {}, examBySystem: {}, investigations: {},
    physiology: { baseline: vitals, deteriorated: vitals }, pharmacology: { rules: [] }, correctDiagnosis: "Test diagnosis",
  };
  const state = bootstrapPatientState("enc-m", "case-m", { patient: { name: "Test", age: 50, sex: "female" } }, truth);
  const investigationInference = async (input: any) => {
    const r = await router.run("investigation", { system: "inv", messages: [{ role: "user", content: JSON.stringify({ key: input.key }) }], json: true });
    return { key: input.key, name: input.requestedName, result: String((r.json as any)?.result ?? "ok"), abnormal: false } as any;
  };
  const engine = new SimulationEngine({ state, truth, systems: new CaseDrivenSystems(), router, investigationInference });
  const orch = new Orchestrator({ engine, router, rubric: {} as any, store, modelCalls });
  return { orch, engine, modelCalls };
}

Deno.test("a text turn: persist() records telemetry AND leaves every call for billing", async () => {
  const store = new MemStore();
  const { orch, modelCalls } = build(new Provider(), store);
  await orch.handleText("When did the pain start?");
  assert(modelCalls.length >= 1, `model calls made: ${modelCalls.length}`);
  assert(store.recorded.length === modelCalls.length, `telemetry ${store.recorded.length} vs ${modelCalls.length}`);
  const billable = spendFromCalls(modelCalls);
  assert(billable.length === modelCalls.filter((c) => c.usage).length && billable.length >= 1,
         `billable items ${billable.length} (before the fix this was 0)`);
});

Deno.test("several persists in one request: each call recorded exactly once, all still billable", async () => {
  const store = new MemStore();
  const { orch, modelCalls } = build(new Provider(), store);
  await orch.handleText("Any shortness of breath?");
  await orch.investigate("troponin");
  await orch.persist();
  await orch.persist();
  assert(store.recorded.length === modelCalls.length, `recorded ${store.recorded.length}, calls ${modelCalls.length}`);
  assert(spendFromCalls(modelCalls).length === modelCalls.filter((c) => c.usage).length, "all billable");
});

Deno.test("telemetry write failure never fails the turn (and billing still sees the calls)", async () => {
  const store = new MemStore(); store.failTelemetry = true;
  const { orch, modelCalls } = build(new Provider(), store);
  const r = await orch.handleText("Do you smoke?");
  assert(r.reply, "turn completed");
  assert(spendFromCalls(modelCalls).length >= 1, "still billable");
});

Deno.test("investigate_many: independent inferences run in parallel, applied in order", async () => {
  const p = new Provider(50);
  const { orch, engine } = build(p, new MemStore());
  const t0 = Date.now();
  const r = await orch.investigateMany(["fbc", "crp", "u&e", "fbc"]);
  const ms = Date.now() - t0;
  assert(r.results.length === 3, `deduped to 3, got ${r.results.length}`);
  assert(r.results.map((x) => x.key).join(",") === "fbc,crp,u&e", r.results.map((x) => x.key).join(","));
  assert(p.maxInFlight === 3, `max concurrent inferences ${p.maxInFlight}`);
  assert(ms < 140, `parallel wall time ${ms} ms (sequential ≈ 150+)`);
  const keys = engine.getState().investigationResults.map((x: any) => x.key);
  assert(keys.join(",") === "fbc,crp,u&e", `chart order ${keys}`);
});

Deno.test("investigate_many sequential mode (SIM_PARALLEL_INVESTIGATIONS=0) keeps one-at-a-time", async () => {
  const p = new Provider(10);
  const { orch } = build(p, new MemStore());
  await orch.investigateMany(["fbc", "crp"], false);
  assert(p.maxInFlight === 1, `max concurrent ${p.maxInFlight}`);
});

// ---- SupabaseSimStore: optimistic concurrency --------------------------------

Deno.test("store: saves with the loaded version; a stale save throws StateConflictError", async () => {
  let version = 4;
  const db = new FakeSupabase({
    sim_save_state: (a: any) => a.p_expected_version === version ? { data: ++version } : { data: null },
  });
  db.tables.set("simulator_patient_state", [{ encounter_id: "e1", state: { encounterId: "e1", x: 1 }, version: 4 }]);
  const store = new SupabaseSimStore(db as any);
  const s = await store.loadState("e1");
  await store.saveState(s as any);                                   // 4 → 5
  assert(version === 5, `version ${version}`);
  await store.saveState(s as any);                                   // uses 5 → 6 (store tracks its own saves)
  assert(version === 6, `version ${version}`);
  version = 9;                                                       // another request saved meanwhile
  let threw = false;
  try { await store.saveState(s as any); } catch (e) { threw = e instanceof StateConflictError; }
  assert(threw, "stale save rejected");
});

Deno.test("store: before the migration (no sim_save_state) falls back to the legacy upsert", async () => {
  const db = new FakeSupabase({});
  db.tables.set("simulator_patient_state", [{ encounter_id: "e1", state: { encounterId: "e1" }, version: 0 }]);
  const store = new SupabaseSimStore(db as any);
  const s = await store.loadState("e1");
  await store.saveState({ ...(s as any), encounterId: "e1" });
  assert(db.tableCalls.some((c) => c.table === "simulator_patient_state" && c.op === "upsert"), "legacy upsert used");
});

Deno.test("store: a failed state write is an error (not silently swallowed)", async () => {
  const db = new FakeSupabase({});
  db.failNext("simulator_patient_state", "upsert", { code: "08006", message: "down" });
  const store = new SupabaseSimStore(db as any);
  let threw = false;
  try { await store.saveState({ encounterId: "e1" } as any); } catch { threw = true; }
  assert(threw, "saveState throws on DB error");
});

Deno.test("store: performance is written once per encounter (upsert ignoreDuplicates)", async () => {
  const db = new FakeSupabase({});
  const store = new SupabaseSimStore(db as any);
  await store.savePerformance({ encounterId: "e1", overallScore: 70 });
  const c = db.tableCalls.find((x) => x.table === "simulator_performance")!;
  assert(c.op === "upsert" && c.opts?.onConflict === "encounter_id" && c.opts?.ignoreDuplicates === true, JSON.stringify(c));
});

Deno.test("store: model-call telemetry is one batched insert tagged with the request id", async () => {
  const db = new FakeSupabase({});
  const store = new SupabaseSimStore(db as any, { requestId: "req-abcdef12" });
  await store.recordModelCalls("e1", [{ role: "a" }, { role: "b" }, { role: "c" }]);
  const inserts = db.tableCalls.filter((x) => x.table === "simulator_model_calls");
  assert(inserts.length === 1 && inserts[0].payload.length === 3, "one batch");
  assert(inserts[0].payload.every((r: any) => r.log.requestId === "req-abcdef12"), "tagged");
});
