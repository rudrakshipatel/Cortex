// Phase 1 · item 3 + Phase 2 · item 5: input limits, AI classification, rate-limit /
// overdraft / kill-switch responses, request de-dup states.
//   deno test --no-check _shared/sim_guard_test.ts
// deno-lint-ignore-file no-explicit-any
import { checkInputLimits, usesAi, runRequestGuard, claimRequest, replayable, AFTER_END_ACTIONS, INPUT_LIMITS } from "./sim_guard.ts";
import { FakeSupabase } from "./testing/fake_supabase.ts";

function assert(c: unknown, m: string): asserts c { if (!c) throw new Error(m); }
const status = (r: Response | null) => r?.status ?? 200;
const bodyOf = async (r: Response | null) => r ? await r.json() : null;

Deno.test("input limits: text / command / speak / mentor / audio / keys", async () => {
  assert(checkInputLimits({ text: "a".repeat(1000) }) === null, "1000 ok");
  const r = checkInputLimits({ text: "a".repeat(1001) });
  assert(status(r) === 400 && (await bodyOf(r)).error === "input_too_long", "1001 rejected");
  assert(status(checkInputLimits({ command: "x".repeat(501) })) === 400, "command");
  assert(status(checkInputLimits({ action: { type: "speak", text: "x".repeat(601) } })) === 400, "speak");
  assert(checkInputLimits({ action: { type: "speak", text: "x".repeat(600) } }) === null, "speak 600 ok");
  assert(status(checkInputLimits({ action: { type: "mentor", text: "x".repeat(1001) } })) === 400, "mentor");
  assert(status(checkInputLimits({ audio_base64: "A".repeat(INPUT_LIMITS.audioBase64 + 1) })) === 400, "audio");
  assert(status(checkInputLimits({ action: { type: "investigate_many", keys: Array(13).fill("fbc") } })) === 400, "13 keys");
  assert(checkInputLimits({ action: { type: "investigate_many", keys: Array(12).fill("fbc") } }) === null, "12 keys ok");
  assert(status(checkInputLimits({ action: { type: "treat", order: { freeText: "x".repeat(501) } } })) === 400, "order text");
  assert(status(checkInputLimits({ text: "hi" }, "short")) === 400, "bad request id");
  assert(checkInputLimits({ text: "hi" }, "1b4e28ba-2fa1-11d2-883f-0016d3cca427") === null, "uuid request id ok");
});

Deno.test("which requests count as AI (rate-limited)", () => {
  assert(usesAi({ text: "hi" }) && usesAi({ command: "give aspirin" }) && usesAi({ audio_base64: "AA" }), "free text/voice");
  for (const t of ["investigate", "investigate_many", "mentor", "hint", "help", "speak", "ask", "end", "complete_debrief"]) {
    assert(usesAi({ action: { type: t } }), t);
  }
  for (const t of ["monitor", "examine", "diagnose", "differential", "treat", "debrief_status", "escalate", "refer", "transfer", "advance_time"]) {
    assert(!usesAi({ action: { type: t } }), t);
  }
  assert(["end", "complete_debrief", "debrief_status", "monitor"].every((t) => AFTER_END_ACTIONS.has(t)) && !AFTER_END_ACTIONS.has("ask"), "after-end set");
});

const guard = (data: any, error: any = null) => new FakeSupabase({ sim_request_guard: () => ({ data, error }) });
const base = { userId: "u", encounterId: "e", countAi: true, checkOverdraft: true, endpoint: "t" };

Deno.test("guard → 429 per-minute with Retry-After", async () => {
  const r = await runRequestGuard(guard({ allowed: false, error: "rate_limited", scope: "minute", retry_after_seconds: 17 }) as any, base);
  assert(r?.status === 429 && r.headers.get("Retry-After") === "17", `status ${r?.status}`);
  const b = await r!.json();
  assert(b.error === "rate_limited" && b.retry_after_seconds === 17 && /wait a moment/.test(b.message), JSON.stringify(b));
});
Deno.test("guard → 429 per-day and global messages", async () => {
  const d = await (await runRequestGuard(guard({ allowed: false, error: "rate_limited", scope: "day", retry_after_seconds: 100 }) as any, base))!.json();
  assert(/today/.test(d.message), d.message);
  const g = await (await runRequestGuard(guard({ allowed: false, error: "rate_limited", scope: "global", retry_after_seconds: 100 }) as any, base))!.json();
  assert(/busy/.test(g.message), g.message);
});
Deno.test("guard → 402 when the in-case overdraft cap is reached", async () => {
  const r = await runRequestGuard(guard({ allowed: false, error: "insufficient_credits" }) as any, base);
  assert(r?.status === 402 && (await r.json()).error === "insufficient_credits", "402");
});
Deno.test("guard → 503 kill switch", async () => {
  const r = await runRequestGuard(guard({ allowed: false, error: "feature_disabled", retry_after_seconds: 300 }) as any, base);
  assert(r?.status === 503, `${r?.status}`);
});
Deno.test("guard allows; skips the DB entirely for non-AI, non-charged requests; DB error → first request served from the bounded budget", async () => {
  assert(await runRequestGuard(guard({ allowed: true }) as any, base) === null, "allowed");
  const s = guard({ allowed: false });
  assert(await runRequestGuard(s as any, { ...base, countAi: false, checkOverdraft: false }) === null && s.rpcCalls.length === 0, "skipped");
  assert(await runRequestGuard(guard(null, { code: "08006", message: "down" }) as any, base) === null, "DB error → within bounded budget");
  assert(await runRequestGuard(new FakeSupabase({}) as any, base) === null, "missing function → within bounded budget");
});

Deno.test("request de-dup claim states pass through; replay strips audio", async () => {
  for (const st of ["new", "processing", "done", "forbidden"]) {
    const s = new FakeSupabase({ sim_request_claim: () => ({ data: { state: st, response: st === "done" ? { reply: "x" } : undefined } }) });
    const c = await claimRequest(s as any, "e", "req-12345678", "u");
    assert(c.state === st, `${st} → ${c.state}`);
  }
  assert((await claimRequest(new FakeSupabase({}) as any, "e", "req-12345678", "u")).state === "unavailable", "no migration → unavailable (process normally)");
  const r = replayable({ reply: "hi", audio: { base64: "AAAA" }, timings: {}, monitor: { v: 1 } });
  assert(!("audio" in r) && !("timings" in r) && (r as any).monitor.v === 1, JSON.stringify(r));
});
