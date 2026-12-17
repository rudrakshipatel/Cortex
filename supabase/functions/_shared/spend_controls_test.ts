// Staging-blocker item 4: DB-independent emergency stop + fail-closed degraded policy.
//   deno test --no-check --allow-env _shared/spend_controls_test.ts
// deno-lint-ignore-file no-explicit-any
import { degradedPolicy, emergencyStopActive } from "./spend_controls.ts";
import { DEGRADED_LIMITS, resetDegradedBudget, runRequestGuard } from "./sim_guard.ts";
import { dailyCap } from "./limits.ts";
import { FakeSupabase } from "./testing/fake_supabase.ts";

function assert(c: unknown, m: string): asserts c { if (!c) throw new Error(m); }
DEGRADED_LIMITS.rpcTimeoutMs = 50;
const ai = { userId: "u1", encounterId: "e1", countAi: true, checkOverdraft: true, endpoint: "simulator-turn" };
function withEnv(vars: Record<string, string>, f: () => Promise<void>) {
  return async () => {
    for (const [k, v] of Object.entries(vars)) Deno.env.set(k, v);
    try { resetDegradedBudget(); await f(); } finally { for (const k of Object.keys(vars)) Deno.env.delete(k); }
  };
}
const countingDb = () => { const calls: string[] = []; const db = new FakeSupabase({
  sim_request_guard: () => { calls.push("guard"); return { data: { allowed: true } }; },
  increment_ai_usage: () => { calls.push("usage"); return { data: 1 }; },
}); return { db, calls }; };
const downDb = () => new FakeSupabase({
  sim_request_guard: () => ({ error: { code: "08006", message: "connection failure" } }),
  increment_ai_usage: () => ({ error: { code: "08006", message: "connection failure" } }),
});

Deno.test("emergency stop parsing: only explicit on-values switch it on", () => {
  for (const v of ["1", "true", "TRUE", " on ", "yes"]) assert(emergencyStopActive(() => v), v);
  for (const v of [undefined, "", "0", "false", "off", "no", "maybe"]) assert(!emergencyStopActive(() => v), String(v));
  assert(degradedPolicy(() => "closed") === "closed" && degradedPolicy(() => "CLOSED ") === "closed", "closed");
  for (const v of [undefined, "", "bounded", "open", "x"]) assert(degradedPolicy(() => v) === "bounded", String(v));
});

Deno.test("AI_EMERGENCY_STOP=1: simulator AI requests get 503 feature_disabled with NO database or provider call",
  withEnv({ AI_EMERGENCY_STOP: "1" }, async () => {
    const { db, calls } = countingDb();
    const r = await runRequestGuard(db as any, ai);
    const b = await r!.json();
    assert(r!.status === 503 && b.error === "feature_disabled" && r!.headers.get("Retry-After") === "300", JSON.stringify(b));
    assert(calls.length === 0, `no DB call: ${calls}`);
  }));

Deno.test("AI_EMERGENCY_STOP=1 also stops ask-ai / image / speech-to-text (dailyCap) without a DB call",
  withEnv({ AI_EMERGENCY_STOP: "true" }, async () => {
    const { db, calls } = countingDb();
    const r = await dailyCap(db as any, "u1", "ask-ai");
    assert(r?.status === 503 && (await r.json()).feature === "ask-ai" && calls.length === 0, "stopped");
  }));

Deno.test("AI_EMERGENCY_STOP=1 never blocks non-AI simulator actions (end, debrief status, monitor)",
  withEnv({ AI_EMERGENCY_STOP: "1" }, async () => {
    const { db } = countingDb();
    assert(await runRequestGuard(db as any, { ...ai, countAi: false }) === null, "non-AI allowed");
  }));

Deno.test("emergency stop off: normal path unchanged (DB guard consulted, request allowed)", async () => {
  Deno.env.delete("AI_EMERGENCY_STOP");
  const { db, calls } = countingDb();
  assert(await runRequestGuard(db as any, ai) === null && calls[0] === "guard", "guard consulted");
  assert(await dailyCap(db as any, "u1", "ask-ai") === null && calls[1] === "usage", "usage consulted");
});

Deno.test("AI_DEGRADED_POLICY=closed: DB down → every AI request 503s (no per-instance leak at all)",
  withEnv({ AI_DEGRADED_POLICY: "closed" }, async () => {
    for (let i = 0; i < 5; i++) {
      const r = await runRequestGuard(downDb() as any, ai);
      assert(r?.status === 503 && (await r.json()).error === "temporarily_unavailable", "sim closed");
      const c = await dailyCap(downDb() as any, "u1", "ask-ai");
      assert(c?.status === 503, "aux closed");
    }
    assert(await runRequestGuard(downDb() as any, { ...ai, countAi: false }) === null, "non-AI still allowed");
  }));

Deno.test("default policy (bounded): DB down → the per-instance budget still applies", async () => {
  Deno.env.delete("AI_DEGRADED_POLICY"); resetDegradedBudget();
  assert(await runRequestGuard(downDb() as any, ai) === null, "first request served in bounded mode");
});
