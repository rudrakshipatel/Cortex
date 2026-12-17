// Metering (Phase 1 · item 2): pricing of every billable call, idempotent charges,
// retry on a transient DB error, legacy fallback, failures never throw.
//   deno test --no-check _shared/credits_test.ts
// deno-lint-ignore-file no-explicit-any
import { chargeCredits, spendFromCalls, costOf, loadPrices } from "./credits.ts";
import { FakeSupabase } from "./testing/fake_supabase.ts";
import type { ModelCallLog } from "./simulator/model_router.ts";

function assert(c: unknown, m: string): asserts c { if (!c) throw new Error(m); }
const near = (a: number, b: number) => Math.abs(a - b) < 1e-12;

// Live ai_price_list (2026-12-17) — prices are read, never invented.
const PRICES = [
  { key: "gemini-2.5-flash:in", usd: 3e-7 }, { key: "gemini-2.5-flash:out", usd: 2.5e-6 },
  { key: "gpt-4o-mini:in", usd: 1.5e-7 }, { key: "gpt-4o-mini:out", usd: 6e-7 },
  { key: "tts:elevenlabs", usd: 0.0000476 }, { key: "stt:deepgram", usd: 0.0000717 },
  { key: "default:in", usd: 3e-7 }, { key: "default:out", usd: 2.5e-6 },
];
function service(handlers: Record<string, any> = {}) {
  const s = new FakeSupabase(handlers);
  s.tables.set("ai_price_list", PRICES);
  return s;
}
const call = (role: string, model: string, provider: string, usage: any, ok = true): ModelCallLog =>
  ({ role, spec: { provider, model }, ok, latencyMs: 1, usage } as any);

const TURN_CALLS: ModelCallLog[] = [
  call("patient_conversation", "gemini-2.5-flash", "gemini", { inputTokens: 2000, outputTokens: 80 }),
  call("investigation", "gemini-2.5-flash", "gemini", { inputTokens: 3000, outputTokens: 300 }),
  call("clinical_tutor", "gpt-4o-mini", "openai", { inputTokens: 1000, outputTokens: 500 }),   // tutor fallback
  call("tts", "eleven_flash_v2_5", "elevenlabs", { chars: 120 }),
  call("stt", "nova-3", "deepgram", { audioSeconds: 4 }),
  call("patient_conversation", "gemini-2.5-flash", "gemini", undefined, false),  // failed, no usage → free
];
const EXPECTED_USD = 2000 * 3e-7 + 80 * 2.5e-6 + 3000 * 3e-7 + 300 * 2.5e-6 + 1000 * 1.5e-7 + 500 * 6e-7
  + 120 * 0.0000476 + 4 * 0.0000717;

Deno.test("every billable call of a turn is priced with the existing price list", async () => {
  const items = spendFromCalls(TURN_CALLS);
  assert(items.length === 5, `5 billable items, got ${items.length}`);
  const prices = await loadPrices(service() as any);
  const usd = items.reduce((s, it) => s + costOf(it, prices), 0);
  assert(near(usd, EXPECTED_USD), `usd ${usd} vs ${EXPECTED_USD}`);
});

Deno.test("request-scoped ref → credits_charge_once with the full amount + per-model meta", async () => {
  const s = service({ credits_charge_once: () => ({ data: { total: 41.5 } }) });
  const r = await chargeCredits(s as any, "u1", "sim_turn", { calls: TURN_CALLS }, "enc-1:req-12345678");
  assert(r.balance === 41.5 && !r.failed, JSON.stringify(r));
  const c = s.rpcCalls.find((x) => x.name === "credits_charge_once")!;
  assert(c.args.p_ref === "enc-1:req-12345678", "ref passed");
  assert(near(c.args.p_usd, Number(EXPECTED_USD.toFixed(8))), `usd ${c.args.p_usd}`);
  assert(c.args.p_meta["gemini-2.5-flash:in"] === 5000 && c.args.p_meta["tts:elevenlabs:chars"] === 120, JSON.stringify(c.args.p_meta));
});

Deno.test("duplicate submission is reported, not charged twice", async () => {
  let charged = 0;
  const s = service({ credits_charge_once: (_a: any, n: number) => { if (n === 1) charged++; return { data: { total: 10, duplicate: n > 1 } }; } });
  const a = await chargeCredits(s as any, "u1", "sim_turn", { calls: TURN_CALLS }, "enc-1:req-dup00001");
  const b = await chargeCredits(s as any, "u1", "sim_turn", { calls: TURN_CALLS }, "enc-1:req-dup00001");
  assert(!a.duplicate && b.duplicate === true && charged === 1, JSON.stringify({ a, b, charged }));
});

Deno.test("transient DB failure is retried once (safe: idempotent)", async () => {
  const s = service({ credits_charge_once: (_a: any, n: number) => n === 1 ? { error: { code: "08006", message: "connection reset" } } : { data: { total: 7 } } });
  const r = await chargeCredits(s as any, "u1", "sim_turn", { calls: TURN_CALLS }, "enc-1:req-retry001");
  assert(r.balance === 7, JSON.stringify(r));
  assert(s.rpcCalls.filter((c) => c.name === "credits_charge_once").length === 2, "2 attempts");
});

Deno.test("persistent DB failure → failed:true, never throws, amount reported for reconciliation", async () => {
  const s = service({ credits_charge_once: () => ({ error: { code: "08006", message: "down" } }) });
  const r = await chargeCredits(s as any, "u1", "sim_turn", { calls: TURN_CALLS }, "enc-1:req-fail0001");
  assert(r.failed === true && near(r.usd, EXPECTED_USD), JSON.stringify(r));
});

Deno.test("migration not applied → legacy credits_charge, exactly once", async () => {
  const s = service({ credits_charge: () => ({ data: { total: 3 } }) });   // no credits_charge_once handler → PGRST202
  const r = await chargeCredits(s as any, "u1", "sim_voice", { calls: TURN_CALLS }, "enc-1:req-legacy01");
  assert(r.balance === 3, JSON.stringify(r));
  assert(s.rpcCalls.filter((c) => c.name === "credits_charge").length === 1, "one legacy charge");
});

Deno.test("legacy (bare) refs use credits_charge and are not retried", async () => {
  const s = service({ credits_charge: () => ({ error: { code: "08006", message: "down" } }) });
  const r = await chargeCredits(s as any, "u1", "image", { extra: [{ kind: "image", model: "gpt-image-1", images: 1 }] }, "enc-1");
  assert(r.failed && s.rpcCalls.length === 1, `calls ${s.rpcCalls.length}`);
});

Deno.test("nothing billable → no charge call at all", async () => {
  const s = service({ credits_charge_once: () => ({ data: {} }) });
  const r = await chargeCredits(s as any, "u1", "sim_action", { calls: [call("nlu", "gemini-2.5-flash", "gemini", undefined, false)] }, "enc-1:req-free0001");
  assert(r.usd === 0 && s.rpcCalls.length === 0, JSON.stringify(r));
});

Deno.test("a hung charge RPC times out and is retried once; the at-most-once ref makes the retry safe", async () => {
  let calls = 0;
  const s = service({
    credits_charge_once: () => { calls++; return calls === 1 ? new Promise(() => {}) as any : { data: { total: 90 } }; },
  });
  const orig = globalThis.setTimeout;
  // shorten only the 8 s charge timeout for the test
  (globalThis as any).setTimeout = (f: () => void, ms?: number) => orig(f, ms !== undefined && ms >= 8000 ? 20 : ms);
  try {
    const r = await chargeCredits(s as any, "u1", "sim_turn", { calls: TURN_CALLS }, "enc-1:req-hang0001");
    assert(!r.failed && calls === 2 && r.balance === 90, JSON.stringify({ r, calls }));
  } finally { (globalThis as any).setTimeout = orig; }
});
