// Pure decision logic for the RevenueCat webhook (no I/O) — unit-tested in
// logic_test.ts. Entitlement rules are exactly the ones the webhook always used.

// Event types that mean "Pro is active right now".
export const ACTIVE = new Set([
  "INITIAL_PURCHASE", "RENEWAL", "PRODUCT_CHANGE", "UNCANCELLATION",
  "NON_RENEWING_PURCHASE", "SUBSCRIPTION_EXTENDED", "TRANSFER",
]);
// Consumable top-up packs → credits they add.
export const TOPUPS: Record<string, number> = {
  "com.docriddles.cortex.credits500": 500,
  "com.docriddles.cortex.credits1000": 1000,
  "com.docriddles.cortex.credits2000": 2000,
};
// Event types that end access right away.
export const INACTIVE = new Set(["EXPIRATION", "SUBSCRIPTION_PAUSED"]);
// Access continues until expiration_at: CANCELLATION = auto-renew turned off
// (they keep Pro for the period they paid for); BILLING_ISSUE = Apple is retrying
// the payment (grace period). EXPIRATION is what actually ends Pro. For a refund,
// RevenueCat sets expiration_at to the refund time, so it ends immediately.
export const UNTIL_EXPIRY = new Set(["CANCELLATION", "BILLING_ISSUE"]);


const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export type Decision =
  | { kind: "ignore"; reason: string }
  | { kind: "topup"; user: string; credits: number; txn: string; productId: string }
  | { kind: "subscription"; user: string; type: string; active: boolean; expiresAt: string | null;
      eventAt: string | null; grantCredits: boolean; isTrial: boolean; trialCredits: number; productId: string };

/** What a RevenueCat event means for Curion. `now` is injectable for tests. */
export function decide(ev: Record<string, unknown>, now = Date.now()): Decision {
  const type = String(ev["type"] ?? "");
  const appUserId = String(ev["app_user_id"] ?? "");
  const entitlements = (ev["entitlement_ids"] as string[] | undefined) ?? [];
  const productId = String(ev["product_id"] ?? "");
  // app_user_id must be the Supabase auth uid (set via Purchases.logIn). Ignore anonymous ids.
  const isUuid = UUID.test(appUserId);

  // ---- Credit top-up pack (consumable) ----
  if (TOPUPS[productId] !== undefined) {
    if (type !== "NON_RENEWING_PURCHASE") return { kind: "ignore", reason: `topup ${type}` };
    // Bought before sign-in: RevenueCat aliases it to the user on logIn and re-sends.
    if (!isUuid) return { kind: "ignore", reason: "anonymous app_user_id" };
    const txn = String(ev["transaction_id"] ?? ev["original_transaction_id"] ?? ev["id"] ?? "");
    return { kind: "topup", user: appUserId, credits: TOPUPS[productId], txn, productId };
  }

  // We only care about the "pro" entitlement.
  if (entitlements.length && !entitlements.includes("pro")) return { kind: "ignore", reason: "not pro" };
  if (!isUuid) return { kind: "ignore", reason: "anonymous app_user_id" };

  const expMs = ev["expiration_at_ms"] as number | undefined;
  const expiresAt = expMs ? new Date(expMs).toISOString() : null;
  const active = ACTIVE.has(type) ? true
    : INACTIVE.has(type) ? false
    : UNTIL_EXPIRY.has(type) ? (!!expMs && expMs > now)
    : null;
  if (active === null) return { kind: "ignore", reason: type };

  const evMs = ev["event_timestamp_ms"] as number | undefined;
  const isTrial = String(ev["period_type"] ?? "") === "TRIAL";
  const boughtMs = ev["purchased_at_ms"] as number | undefined;
  // Yearly plan → 7-day trial (100 credits); monthly → 3-day trial (50).
  const yearly = /year|annual/i.test(productId) || (!!expMs && !!boughtMs && expMs - boughtMs >= 5 * 86_400_000);
  return {
    kind: "subscription", user: appUserId, type, active, expiresAt,
    eventAt: evMs ? new Date(evMs).toISOString() : null,
    // Credits: trial grant / fresh paid period on purchase or renewal; anything else refreshes (or lapses).
    grantCredits: active && (type === "INITIAL_PURCHASE" || type === "RENEWAL"),
    isTrial, trialCredits: yearly ? 100 : 50, productId,
  };
}
