// Edge Function: "revenuecat-webhook" — the ONLY writer of server-side Pro state.
// RevenueCat POSTs subscription lifecycle events here; we upsert public.subscribers
// so the backend (is_pro) knows who is Pro. The app never sets its own Pro status.
//
// Required secrets (supabase secrets set):
//   RC_WEBHOOK_SECRET        – shared secret; RevenueCat sends it in Authorization
//   SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY are injected automatically
//
// Configure in RevenueCat → Integrations → Webhooks:
//   URL:  https://<project>.functions.supabase.co/revenuecat-webhook
//   Authorization header:  Bearer <RC_WEBHOOK_SECRET>
//
// The app must call Purchases.logIn(<supabase uid>) so app_user_id == auth uid.
//
// AI credits:
//   • Credit top-up packs are consumables (NON_RENEWING_PURCHASE, no entitlement).
//     They add PAID credits, once per store transaction id, and never touch Pro.
//   • Trial start (INITIAL_PURCHASE, period_type TRIAL): monthly plan's 3-day trial
//     gets 50 credits, yearly plan's 7-day trial gets 100.
//   • A paid purchase or renewal (incl. trial → paid conversion) starts a fresh
//     1,000-credit period (10 or fewer leftover credits carry over).
//   • Any other Pro event just refreshes (or lapses) the allowance.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

// Event types that mean "Pro is active right now".
const ACTIVE = new Set([
  "INITIAL_PURCHASE", "RENEWAL", "PRODUCT_CHANGE", "UNCANCELLATION",
  "NON_RENEWING_PURCHASE", "SUBSCRIPTION_EXTENDED", "TRANSFER",
]);
// Consumable top-up packs → credits they add.
const TOPUPS: Record<string, number> = {
  "com.docriddles.cortex.credits500": 500,
  "com.docriddles.cortex.credits1000": 1000,
  "com.docriddles.cortex.credits2000": 2000,
};
// Event types that end access right away.
const INACTIVE = new Set(["EXPIRATION", "SUBSCRIPTION_PAUSED"]);
// Access continues until expiration_at: CANCELLATION = auto-renew turned off
// (they keep Pro for the period they paid for); BILLING_ISSUE = Apple is retrying
// the payment (grace period). EXPIRATION is what actually ends Pro. For a refund,
// RevenueCat sets expiration_at to the refund time, so it ends immediately.
const UNTIL_EXPIRY = new Set(["CANCELLATION", "BILLING_ISSUE"]);

// Records a purchase made with a promo into public.promo_purchases (see
// supabase/promo_tracking.sql), once per person per code:
//   • iOS: RevenueCat sends offer_code when an App Store offer code was redeemed.
//   • Android: Play doesn't send the code. The discounted first month arrives as
//     period_type INTRO; the code is the one this user claimed in the app
//     (promo_redemptions). The monthly plan's 3-day trial is TRIAL, not INTRO.
// Errors are logged only — this must never affect Pro or credits.
// deno-lint-ignore no-explicit-any
async function recordPromo(admin: any, ev: Record<string, unknown>, uid: string, type: string, productId: string) {
  try {
    if (type !== "INITIAL_PURCHASE" && type !== "RENEWAL" && type !== "PRODUCT_CHANGE") return;
    const store = String(ev["store"] ?? "");
    const periodType = String(ev["period_type"] ?? "");
    const offer = ev["offer_code"] ? String(ev["offer_code"]) : null;
    let platform: "ios" | "android";
    let code: string | null = null;
    if (store === "APP_STORE" || store === "MAC_APP_STORE") {
      if (!offer) return;
      platform = "ios";
      code = offer.toUpperCase();
    } else if (store === "PLAY_STORE") {
      if (periodType !== "INTRO") return;
      platform = "android";
      const { data } = await admin.from("promo_redemptions").select("code, claimed_at")
        .eq("user_id", uid).order("claimed_at", { ascending: false }).limit(1);
      code = data?.[0]?.code ?? offer?.toUpperCase() ?? "UNKNOWN_PLAY_OFFER";
    } else return;
    const ms = ev["purchased_at_ms"] as number | undefined;
    const txn = String(ev["transaction_id"] ?? ev["id"] ?? "");
    const { error } = await admin.from("promo_purchases").upsert({
      user_id: uid,
      platform,
      code,
      store_offer: offer,
      product_id: productId,
      period_type: periodType,
      price: ev["price"] ?? null,
      price_local: ev["price_in_purchased_currency"] ?? null,
      currency: ev["currency"] ?? null,
      transaction_id: txn,
      rc_event_id: String(ev["id"] ?? ""),
      purchased_at: ms ? new Date(ms).toISOString() : null,
    }, { onConflict: "user_id,code,platform", ignoreDuplicates: true });
    if (error) console.error("promo_purchases", error);
  } catch (e) {
    console.error("recordPromo", e);
  }
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  // Verify the shared secret RevenueCat is configured to send.
  const expected = Deno.env.get("RC_WEBHOOK_SECRET");
  const got = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!expected || got !== expected) return json({ error: "unauthorized" }, 401);

  let body: { event?: Record<string, unknown> };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  const ev = body.event ?? {};
  const type = String(ev["type"] ?? "");
  const appUserId = String(ev["app_user_id"] ?? "");
  const entitlements = (ev["entitlement_ids"] as string[] | undefined) ?? [];
  const productId = String(ev["product_id"] ?? "");

  // app_user_id must be the Supabase auth uid (set via Purchases.logIn). Ignore anonymous ids.
  const isUuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(appUserId);

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  // ---- Credit top-up pack (consumable) ----------------------------------------
  if (TOPUPS[productId] !== undefined) {
    if (type !== "NON_RENEWING_PURCHASE") return json({ ok: true, ignored: `topup ${type}` });
    if (!isUuid) {
      // Bought before sign-in: RevenueCat aliases it to the user on logIn and
      // re-sends; nothing to credit to an anonymous id.
      console.warn("topup for anonymous app_user_id", appUserId, productId);
      return json({ ok: true, ignored: "anonymous app_user_id" });
    }
    const txn = String(ev["transaction_id"] ?? ev["original_transaction_id"] ?? ev["id"] ?? "");
    const { data, error } = await admin.rpc("credits_add_topup", {
      p_user: appUserId, p_credits: TOPUPS[productId], p_txn: txn, p_product: productId,
    });
    if (error) { console.error("credits_add_topup", error); return json({ error: "db" }, 500); }
    return json({ ok: true, user: appUserId, topup: TOPUPS[productId], balance: data?.total });
  }

  // We only care about the "pro" entitlement.
  if (entitlements.length && !entitlements.includes("pro")) return json({ ok: true, ignored: "not pro" });
  if (!isUuid) return json({ ok: true, ignored: "anonymous app_user_id" });

  const expMs = ev["expiration_at_ms"] as number | undefined;
  const expires_at = expMs ? new Date(expMs).toISOString() : null;

  const active = ACTIVE.has(type) ? true
    : INACTIVE.has(type) ? false
    : UNTIL_EXPIRY.has(type) ? (!!expMs && expMs > Date.now())
    : null;
  if (active === null) return json({ ok: true, ignored: type });

  const { error } = await admin.from("subscribers").upsert({
    user_id: appUserId,
    entitlement: "pro",
    is_active: active,
    expires_at,
    rc_app_user_id: appUserId,
    updated_at: new Date().toISOString(),
  }, { onConflict: "user_id" });

  if (error) { console.error("subscribers upsert", error); return json({ error: "db" }, 500); }
  // Promo tracking (never blocks the Pro update above).
  if (active) await recordPromo(admin, ev, appUserId, type, productId);
  // Credits: trial grant / fresh paid period, or refresh (lapse) the allowance.
  if (active && (type === "INITIAL_PURCHASE" || type === "RENEWAL")) {
    const isTrial = String(ev["period_type"] ?? "") === "TRIAL";
    const boughtMs = ev["purchased_at_ms"] as number | undefined;
    // Yearly plan → 7-day trial (100 credits); monthly → 3-day trial (50).
    const yearly = /year|annual/i.test(productId)
      || (!!expMs && !!boughtMs && expMs - boughtMs >= 5 * 86_400_000);
    const { error: credErr } = await admin.rpc("credits_on_subscription", {
      p_user: appUserId,
      p_event_id: String(ev["id"] ?? ""),
      p_trial: isTrial,
      p_trial_credits: yearly ? 100 : 50,
      p_trial_end: expires_at,
    });
    if (credErr) console.error("credits_on_subscription", credErr);
  } else {
    const { error: credErr } = await admin.rpc("credits_refresh", { p_user: appUserId });
    if (credErr) console.error("credits_refresh", credErr);
  }
  return json({ ok: true, user: appUserId, active });
});
