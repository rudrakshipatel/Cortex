// Final pass · known issue 4: the guard no longer fails OPEN. When limits can't be
// verified (RPC error / timeout / missing / throws) AI requests are bounded by a
// per-instance in-memory budget, then refused with a recoverable 503.
//   deno test --no-check _shared/sim_guard_degraded_test.ts
// deno-lint-ignore-file no-explicit-any
import { runRequestGuard, claimRequest, takeDegradedBudget, resetDegradedBudget, DEGRADED_LIMITS } from "./sim_guard.ts";
import { creditGate } from "./credits.ts";
import { FakeSupabase } from "./testing/fake_supabase.ts";

function assert(c: unknown, m: string): asserts c { if (!c) throw new Error(m); }
DEGRADED_LIMITS.rpcTimeoutMs = 50;
const ai = (u = "u1") => ({ userId: u, encounterId: "e1", countAi: true, checkOverdraft: true, endpoint: "simulator-turn" });
const failing = (kind: "error" | "missing" | "hang" | "throw") => new FakeSupabase(kind === "missing" ? {} : {
  sim_request_guard: () => kind === "error" ? { error: { code: "08006", message: "connection failure" } }
    : kind === "hang" ? new Promise(() => {}) as any
    : (() => { throw new Error("socket hang up"); })(),
});

async function drain(db: FakeSupabase, user: string, n: number) {
  const out: (number | null)[] = [];
  for (let i = 0; i < n; i++) out.push((await runRequestGuard(db as any, ai(user)))?.status ?? null);
  return out;
}

for (const kind of ["error", "missing", "hang", "throw"] as const) {
  Deno.test(`guard ${kind}: AI requests bounded to ${DEGRADED_LIMITS.perUserPerMinute}/min per user, then 503 temporarily_unavailable`, async () => {
    resetDegradedBudget();
    const t0 = Date.now();
    const res = await drain(failing(kind), "u-" + kind, DEGRADED_LIMITS.perUserPerMinute + 2);
    const allowed = res.filter((s) => s === null).length, refused = res.filter((s) => s === 503).length;
    assert(allowed === DEGRADED_LIMITS.perUserPerMinute && refused === 2, `${kind}: allowed ${allowed}, refused ${refused}`);
    if (kind === "hang") assert(Date.now() - t0 < 3000, "a hung RPC doesn't hang the request (timeout)");
    const r = await runRequestGuard(failing(kind) as any, ai("u-" + kind));
    const b = await r!.json();
    assert(r!.status === 503 && b.error === "temporarily_unavailable" && r!.headers.get("Retry-After") === String(DEGRADED_LIMITS.retryAfterSeconds), JSON.stringify(b));
  });
}

Deno.test("degraded budget: one user can't use up another's; the instance-wide cap bounds everyone", async () => {
  resetDegradedBudget();
  await drain(failing("error"), "heavy", DEGRADED_LIMITS.perUserPerMinute + 5);
  assert(await runRequestGuard(failing("error") as any, ai("light")) === null, "another user still served");
  resetDegradedBudget();
  let served = 0;
  for (let u = 0; u < 40; u++) for (let i = 0; i < 5; i++) if (takeDegradedBudget("user" + u)) served++;
  assert(served === DEGRADED_LIMITS.perInstancePerMinute, `instance cap ${served}`);
});

Deno.test("degraded budget recovers after a minute (no permanent lock-out)", () => {
  resetDegradedBudget();
  const t = 1_000_000;
  for (let i = 0; i < DEGRADED_LIMITS.perUserPerMinute; i++) assert(takeDegradedBudget("u", t), "within budget");
  assert(!takeDegradedBudget("u", t + 1000), "over budget");
  assert(takeDegradedBudget("u", t + 61_000), "a minute later: allowed again");
});

Deno.test("non-AI requests are never refused or counted when the guard is down", async () => {
  resetDegradedBudget();
  for (let i = 0; i < 50; i++) {
    const r = await runRequestGuard(failing("error") as any, { ...ai(), countAi: false, checkOverdraft: true });
    assert(r === null, "non-AI allowed");
  }
  assert(takeDegradedBudget("u1"), "budget untouched by non-AI requests");
});

Deno.test("healthy guard: the DB decision is used and the in-memory budget isn't consumed", async () => {
  resetDegradedBudget();
  const db = new FakeSupabase({ sim_request_guard: () => ({ data: { allowed: true } }) });
  for (let i = 0; i < 100; i++) assert(await runRequestGuard(db as any, ai()) === null, "allowed by DB");
  for (let i = 0; i < DEGRADED_LIMITS.perUserPerMinute; i++) assert(takeDegradedBudget("u1"), "budget still full");
});

Deno.test("partial failure: credit gate down → marked degraded, still charged; guard (DB ok) stays authoritative", async () => {
  resetDegradedBudget();
  const db = new FakeSupabase({
    credits_gate: () => new Promise(() => {}) as any,
    sim_request_guard: () => ({ data: { allowed: false, error: "insufficient_credits" } }),
  });
  const gate = await creditGate(db as any, "u1", "case1");
  assert(gate.degraded && gate.allowed && gate.charge, JSON.stringify(gate));
  const r = await runRequestGuard(db as any, { ...ai(), checkOverdraft: gate.charge });
  assert(r?.status === 402, "overdraft cap still enforced by the guard");
});

Deno.test("request de-dup claim RPC hanging → 'unavailable' quickly (request proceeds, bounded by the guard)", async () => {
  const db = new FakeSupabase({ sim_request_claim: () => new Promise(() => {}) as any });
  const t0 = Date.now();
  const c = await claimRequest(db as any, "e1", "req-12345678", "u1");
  assert(c.state === "unavailable" && Date.now() - t0 < 2000, `${c.state}`);
});

// ---- ask-ai / simulator-image / elevenlabs-stt-token daily cap (limits.ts) ----
import { dailyCap, DAILY_CAP } from "./limits.ts";

Deno.test("daily cap: under → proceed, over → 429, unchanged when the DB works", async () => {
  resetDegradedBudget();
  assert(await dailyCap(new FakeSupabase({ increment_ai_usage: () => ({ data: 5 }) }) as any, "u", "ask-ai") === null, "under cap");
  const r = await dailyCap(new FakeSupabase({ increment_ai_usage: () => ({ data: DAILY_CAP + 1 }) }) as any, "u", "ask-ai");
  assert(r?.status === 429, `over cap ${r?.status}`);
});

Deno.test("daily cap can't be counted (error / hang / missing) → bounded budget, then 503 (no longer fail-open)", async () => {
  for (const db of [
    new FakeSupabase({ increment_ai_usage: () => ({ error: { code: "08006", message: "down" } }) }),
    new FakeSupabase({ increment_ai_usage: () => new Promise(() => {}) as any }),
    new FakeSupabase({}),
  ]) {
    resetDegradedBudget();
    const res: (number | null)[] = [];
    for (let i = 0; i < DEGRADED_LIMITS.perUserPerMinute + 1; i++) res.push((await dailyCap(db as any, "u", "simulator-image"))?.status ?? null);
    assert(res.filter((x) => x === null).length === DEGRADED_LIMITS.perUserPerMinute && res.at(-1) === 503, JSON.stringify(res));
  }
});
