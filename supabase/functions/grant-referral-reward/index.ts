// Edge Function: grant the referral reward — 1 free month of Pro — once a user
// has referred REFERRAL_THRESHOLD friends who signed up.
//
// The signed-in referrer's app calls this to claim their reward. We verify the
// friend count server-side (never trusting the client), grant a RevenueCat
// PROMOTIONAL entitlement for one month to their RevenueCat app_user_id (which
// the app sets to the Supabase user id via Purchases.logIn), then record the
// claim so it can't be granted twice.
//
// Required secret (set with `supabase secrets set`):
//   REVENUECAT_SECRET_KEY  – a RevenueCat SECRET API key (starts with "sk_"),
//                            from RevenueCat ▸ Project ▸ API keys. NEVER ships
//                            in the app.
// Optional override:
//   REVENUECAT_ENTITLEMENT – default "pro" (must match RevenueCatConfig.entitlementID)
// (SUPABASE_URL, SUPABASE_ANON_KEY and SUPABASE_SERVICE_ROLE_KEY are injected.)

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { logEvent } from "../_shared/log.ts";

const REFERRAL_THRESHOLD = 10;
const ENTITLEMENT = Deno.env.get("REVENUECAT_ENTITLEMENT") ?? "pro";

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL")!;
  const anon = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!);
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: userData } = await anon.auth.getUser(token);
  const uid = userData?.user?.id;
  if (!uid) return json({ error: "Please sign in first." }, 401);

  const admin = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

  // ---- Claim BEFORE granting (closes the check-then-grant race) ----------------
  // A 'pending' row is inserted first; the primary key on user_id means only ONE
  // request can ever hold it, so two concurrent taps can't both reach RevenueCat.
  const { data: existing, error: exErr } = await admin
    .from("referral_rewards").select("*").eq("user_id", uid).maybeSingle();
  if (exErr) { logEvent("error", "referral_read_failed", { user_id: uid, msg: exErr.message }); return json({ error: "Couldn't check your referrals. Please try again." }, 500); }
  if (existing) {
    if (existing.status === "pending") return json({ error: "Your free month is being applied — check back in a minute." }, 409);
    return json({ granted: true, already: true });
  }

  // Verify the friend count server-side.
  const { count, error: countErr } = await admin
    .from("referrals").select("*", { count: "exact", head: true }).eq("referrer_id", uid);
  if (countErr) {
    logEvent("error", "referral_count_failed", { user_id: uid, msg: countErr.message });
    return json({ error: "Couldn't check your referrals. Please try again." }, 500);
  }
  if ((count ?? 0) < REFERRAL_THRESHOLD) {
    return json({ error: `You need ${REFERRAL_THRESHOLD} friends to claim this. You have ${count ?? 0}.` }, 400);
  }

  const secret = Deno.env.get("REVENUECAT_SECRET_KEY");
  if (!secret) {
    logEvent("error", "referral_not_configured", {});
    return json({ error: "Rewards aren't configured yet. Please contact support." }, 500);
  }

  // Take the claim. Before the status column exists (migration pending) the row
  // is inserted as a plain granted row — still unique, so still claim-once.
  let { error: claimErr } = await admin.from("referral_rewards").insert({ user_id: uid, status: "pending" });
  const statusColumn = !(claimErr && /status/i.test(claimErr.message ?? "") && claimErr.code !== "23505");
  if (!statusColumn) ({ error: claimErr } = await admin.from("referral_rewards").insert({ user_id: uid }));
  if (claimErr) {
    if (claimErr.code === "23505") return json({ granted: true, already: true });   // lost the race to a concurrent tap
    logEvent("error", "referral_claim_failed", { user_id: uid, msg: claimErr.message });
    return json({ error: "Couldn't grant your free month right now. Please try again." }, 500);
  }
  const release = async () => {
    const { error } = await admin.from("referral_rewards").delete().eq("user_id", uid);
    if (error) logEvent("error", "referral_release_failed", { user_id: uid, msg: error.message });
  };

  // Grant 1 month of the Pro entitlement via RevenueCat.
  const rcURL = `https://api.revenuecat.com/v1/subscribers/${encodeURIComponent(uid)}/entitlements/${encodeURIComponent(ENTITLEMENT)}/promotional`;
  let rc: Response;
  try {
    rc = await fetch(rcURL, {
      method: "POST",
      headers: { "Authorization": `Bearer ${secret}`, "Content-Type": "application/json" },
      body: JSON.stringify({ duration: "monthly" }),
      signal: AbortSignal.timeout(15_000),
    });
  } catch (e) {
    // Outcome unknown (timeout / network): KEEP the pending claim so a retry can't
    // grant a second month; support can resolve it (see docs/production-readiness).
    logEvent("error", "referral_grant_unknown", { user_id: uid, msg: String(e).slice(0, 200) });
    return json({ error: "We're confirming your free month — check back in a few minutes." }, 502);
  }
  if (!rc.ok) {
    logEvent("error", "referral_grant_failed", { user_id: uid, status: rc.status, msg: (await rc.text()).slice(0, 200) });
    await release();   // definite failure → allow a retry
    return json({ error: "Couldn't grant your free month right now. Please try again." }, 502);
  }

  // Record the grant as final.
  if (statusColumn) {
    const { error: finErr } = await admin.from("referral_rewards")
      .update({ status: "granted", granted_at: new Date().toISOString() }).eq("user_id", uid);
    if (finErr) logEvent("error", "referral_finalize_failed", { user_id: uid, msg: finErr.message });
  }
  logEvent("info", "referral_granted", { user_id: uid });

  return json({ granted: true });
});
