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

// Reliability (2026-12-17):
//   • every event id is processed at most once (public.rc_webhook_events);
//   • events are applied in event_timestamp order — a delayed/stale event can't
//     downgrade a user who has since renewed (public.rc_apply_subscriber);
//   • if ANY required write (Pro state or credits) fails we return 5xx so
//     RevenueCat retries; a failed credit grant is never acknowledged as success.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { decide } from "./logic.ts";
import { logEvent, errText } from "../_shared/log.ts";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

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

const missingFn = (e: { code?: string; message?: string }) =>
  e.code === "PGRST202" || e.code === "42883" || /could not find the function/i.test(e.message ?? "");

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  // Verify the shared secret RevenueCat is configured to send.
  const expected = Deno.env.get("RC_WEBHOOK_SECRET");
  const got = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!expected || got !== expected) return json({ error: "unauthorized" }, 401);

  let body: { event?: Record<string, unknown> };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  const ev = body.event ?? {};
  const eventId = String(ev["id"] ?? "");
  const d = decide(ev);
  const logCtx = { event_id: eventId, type: String(ev["type"] ?? ""), product_id: String(ev["product_id"] ?? "") };
  if (d.kind === "ignore") {
    logEvent("info", "rc_event_ignored", { ...logCtx, reason: d.reason });
    return json({ ok: true, ignored: d.reason });
  }

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
  );

  // ---- Duplicate-event protection ----
  let tracked = false;
  if (eventId) {
    const { data: begin, error } = await admin.rpc("rc_event_begin", {
      p_event_id: eventId, p_user: d.user, p_type: logCtx.type, p_product: logCtx.product_id,
      p_event_at: d.kind === "subscription" ? d.eventAt : null,
    });
    if (error && !missingFn(error)) {
      logEvent("error", "rc_event_begin_failed", { ...logCtx, msg: error.message });
      return json({ error: "db" }, 500);
    }
    if (!error) {
      if (begin?.duplicate) { logEvent("info", "rc_event_duplicate", logCtx); return json({ ok: true, duplicate: true }); }
      if (begin?.in_progress) return json({ error: "in_progress" }, 409);   // RevenueCat retries later
      tracked = true;
    }
  }
  const finish = async (status: string, result?: unknown, err?: string) => {
    if (!tracked) return;
    const { error } = await admin.rpc("rc_event_finish", { p_event_id: eventId, p_status: status, p_result: result ?? null, p_error: err ?? null });
    if (error) logEvent("error", "rc_event_finish_failed", { ...logCtx, msg: error.message });
  };

  try {
    // ---- Credit top-up pack (consumable): once per store transaction id ----
    if (d.kind === "topup") {
      const { data, error } = await admin.rpc("credits_add_topup", {
        p_user: d.user, p_credits: d.credits, p_txn: d.txn, p_product: d.productId,
      });
      if (error) throw new Error(`credits_add_topup: ${error.message}`);
      const result = { ok: true, user: d.user, topup: d.credits, balance: data?.total, duplicate: !!data?.duplicate };
      await finish("done", result);
      logEvent("info", "rc_topup_applied", { ...logCtx, user_id: d.user, credits: d.credits, duplicate: !!data?.duplicate });
      return json(result);
    }

    // ---- Pro state, in event order ----
    let applied = true;
    let reason: string | undefined;
    const { data: ap, error: apErr } = await admin.rpc("rc_apply_subscriber", {
      p_user: d.user, p_active: d.active, p_expires_at: d.expiresAt, p_event_at: d.eventAt, p_type: d.type,
    });
    if (apErr && missingFn(apErr)) {
      // Migration not applied yet → exactly the previous upsert.
      const { error } = await admin.from("subscribers").upsert({
        user_id: d.user, entitlement: "pro", is_active: d.active, expires_at: d.expiresAt,
        rc_app_user_id: d.user, updated_at: new Date().toISOString(),
      }, { onConflict: "user_id" });
      if (error) throw new Error(`subscribers upsert: ${error.message}`);
    } else if (apErr) {
      throw new Error(`rc_apply_subscriber: ${apErr.message}`);
    } else {
      applied = ap?.applied !== false;
      reason = ap?.reason;
    }

    // Promo tracking (never blocks the Pro update above).
    if (applied && d.active) await recordPromo(admin, ev, d.user, d.type, d.productId);

    // ---- Credits ----
    // A purchase/renewal grant is applied even if a newer event already set the
    // Pro state (credits_on_subscription is idempotent per event id). Anything else
    // refreshes the allowance from the CURRENT Pro state (idempotent).
    if (d.grantCredits) {
      const { error } = await admin.rpc("credits_on_subscription", {
        p_user: d.user, p_event_id: eventId, p_trial: d.isTrial,
        p_trial_credits: d.trialCredits, p_trial_end: d.expiresAt,
      });
      if (error) throw new Error(`credits_on_subscription: ${error.message}`);
    } else {
      const { error } = await admin.rpc("credits_refresh", { p_user: d.user });
      if (error) throw new Error(`credits_refresh: ${error.message}`);
    }

    const result = { ok: true, user: d.user, active: d.active, applied, ...(reason ? { reason } : {}) };
    await finish(applied ? "done" : "ignored", result);
    logEvent("info", "rc_event_processed", { ...logCtx, user_id: d.user, active: d.active, applied, reason });
    return json(result);
  } catch (e) {
    await finish("failed", null, errText(e));
    logEvent("error", "rc_event_failed", { ...logCtx, user_id: d.user, msg: errText(e) });
    return json({ error: "db" }, 500);   // RevenueCat retries 5xx with backoff
  }
});
