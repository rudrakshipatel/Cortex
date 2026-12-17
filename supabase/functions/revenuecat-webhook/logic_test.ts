// Phase 2 · item 9: the entitlement rules are unchanged by the refactor; event
// timestamps are now carried for ordering.
//   deno test --no-check revenuecat-webhook/logic_test.ts
import { decide } from "./logic.ts";

function assert(c: unknown, m: string): asserts c { if (!c) throw new Error(m); }
const U = "1b4e28ba-2fa1-11d2-883f-0016d3cca427";
const NOW = Date.UTC(2026, 11, 17);
const ev = (o: Record<string, unknown>) => ({ app_user_id: U, entitlement_ids: ["pro"], product_id: "curion_pro_monthly", ...o });

Deno.test("active / inactive / until-expiry rules (unchanged)", () => {
  for (const t of ["INITIAL_PURCHASE", "RENEWAL", "PRODUCT_CHANGE", "UNCANCELLATION", "NON_RENEWING_PURCHASE", "SUBSCRIPTION_EXTENDED", "TRANSFER"]) {
    const d = decide(ev({ type: t }), NOW); assert(d.kind === "subscription" && d.active, t);
  }
  for (const t of ["EXPIRATION", "SUBSCRIPTION_PAUSED"]) {
    const d = decide(ev({ type: t }), NOW); assert(d.kind === "subscription" && !d.active, t);
  }
  const future = decide(ev({ type: "CANCELLATION", expiration_at_ms: NOW + 86_400_000 }), NOW);
  const past = decide(ev({ type: "BILLING_ISSUE", expiration_at_ms: NOW - 1 }), NOW);
  assert(future.kind === "subscription" && future.active, "cancellation keeps Pro until expiry");
  assert(past.kind === "subscription" && !past.active, "billing issue after expiry");
  assert(decide(ev({ type: "TEST" }), NOW).kind === "ignore", "unknown type ignored");
});

Deno.test("ignored: non-pro entitlement, anonymous ids", () => {
  assert(decide(ev({ type: "RENEWAL", entitlement_ids: ["other"] }), NOW).kind === "ignore", "not pro");
  assert(decide(ev({ type: "RENEWAL", app_user_id: "$RCAnonymousID:abc" }), NOW).kind === "ignore", "anonymous");
});

Deno.test("credits: grant only on active purchase/renewal; trial credits by plan", () => {
  const m = decide(ev({ type: "INITIAL_PURCHASE", period_type: "TRIAL" }), NOW);
  assert(m.kind === "subscription" && m.grantCredits && m.isTrial && m.trialCredits === 50, "monthly trial 50");
  const y = decide(ev({ type: "INITIAL_PURCHASE", period_type: "TRIAL", product_id: "curion_pro_yearly" }), NOW);
  assert(y.kind === "subscription" && y.trialCredits === 100, "yearly trial 100");
  const c = decide(ev({ type: "CANCELLATION", expiration_at_ms: NOW + 1000 }), NOW);
  assert(c.kind === "subscription" && !c.grantCredits, "no grant on cancellation");
});

Deno.test("event timestamp + expiry carried for ordering", () => {
  const d = decide(ev({ type: "RENEWAL", event_timestamp_ms: NOW, expiration_at_ms: NOW + 1000 }), NOW);
  assert(d.kind === "subscription" && d.eventAt === new Date(NOW).toISOString() && d.expiresAt === new Date(NOW + 1000).toISOString(), "timestamps");
});

Deno.test("top-up packs: only NON_RENEWING_PURCHASE for a signed-in user, keyed by store transaction", () => {
  const t = decide({ type: "NON_RENEWING_PURCHASE", app_user_id: U, product_id: "com.docriddles.cortex.credits500", transaction_id: "tx1" }, NOW);
  assert(t.kind === "topup" && t.credits === 500 && t.txn === "tx1", JSON.stringify(t));
  assert(decide({ type: "CANCELLATION", app_user_id: U, product_id: "com.docriddles.cortex.credits500" }, NOW).kind === "ignore", "refund of pack ignored");
  assert(decide({ type: "NON_RENEWING_PURCHASE", app_user_id: "anon", product_id: "com.docriddles.cortex.credits500" }, NOW).kind === "ignore", "anonymous pack");
});
