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
//   • Any Pro-activating event starts / refreshes the 1,000-credit monthly allowance.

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
// Event types that end access.
const INACTIVE = new Set(["CANCELLATION", "EXPIRATION", "BILLING_ISSUE", "SUBSCRIPTION_PAUSED"]);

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

  const active = ACTIVE.has(type) ? true : INACTIVE.has(type) ? false : null;
  if (active === null) return json({ ok: true, ignored: type });

  const expMs = ev["expiration_at_ms"] as number | undefined;
  const expires_at = expMs ? new Date(expMs).toISOString() : null;

  const { error } = await admin.from("subscribers").upsert({
    user_id: appUserId,
    entitlement: "pro",
    is_active: active,
    expires_at,
    rc_app_user_id: appUserId,
    updated_at: new Date().toISOString(),
  }, { onConflict: "user_id" });

  if (error) { console.error("subscribers upsert", error); return json({ error: "db" }, 500); }
  // Start / refresh the monthly 1,000-credit allowance (or lapse it) right away.
  const { error: credErr } = await admin.rpc("credits_refresh", { p_user: appUserId });
  if (credErr) console.error("credits_refresh", credErr);
  return json({ ok: true, user: appUserId, active });
});
