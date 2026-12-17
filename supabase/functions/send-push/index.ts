// =============================================================================
// Curion — send-push  (admin only)
//
// Sends an admin broadcast to every registered device:
//   kind "custom"  → visible notification with the admin's title + message
//   kind "update"  → visible notification; tapping it opens the App Store / Play Store
//   kind "rate_us" → SILENT data push. Apps that are open show the rate-us banner
//                    straight away (or right after the current case); the rest
//                    pick it up from latest_rate_us() the next time they open.
//
// Body: { kind, title?, body?, test?: boolean }
//   test = true → only devices signed in to an admin account (try it on your phone).
//
// Auth: verify_jwt is off; the caller's Supabase JWT must belong to public.admins.
//
// Secrets (set by the owner with `supabase secrets set`, never committed):
//   APNS_KEY_ID, APNS_TEAM_ID, APNS_PRIVATE_KEY   (.p8 contents)  → iPhone
//   FCM_SERVICE_ACCOUNT                           (JSON contents) → Android
// A platform whose secrets are missing is skipped and reported, not an error.
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const IOS_TOPIC = "com.docriddles.cortex";
const CONCURRENCY = 40;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};
const json = (o: unknown, status = 200) =>
  new Response(JSON.stringify(o), { status, headers: { ...cors, "Content-Type": "application/json" } });

type Kind = "custom" | "update" | "rate_us";
interface Device { id: string; apns_token: string; platform: "ios" | "android" }
interface Msg { kind: Kind; id: string; title: string; body: string }
type Outcome = "ok" | "dead" | "fail";

// ---- small crypto helpers ----------------------------------------------------
const enc = new TextEncoder();
const b64url = (buf: ArrayBuffer | Uint8Array) => {
  const bytes = buf instanceof Uint8Array ? buf : new Uint8Array(buf);
  let s = ""; for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
};
const b64urlJson = (o: unknown) => b64url(enc.encode(JSON.stringify(o)));
function pemToDer(pem: string): ArrayBuffer {
  const body = pem.replace(/-----[^-]+-----/g, "").replace(/\\n/g, "").replace(/\s+/g, "");
  const raw = atob(body); const out = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) out[i] = raw.charCodeAt(i);
  return out.buffer;
}

// ---- APNs (token auth, ES256) ------------------------------------------------
let apnsJwt: { at: number; token: string } | null = null;
async function apnsToken(): Promise<string | null> {
  const kid = Deno.env.get("APNS_KEY_ID"), iss = Deno.env.get("APNS_TEAM_ID"), p8 = Deno.env.get("APNS_PRIVATE_KEY");
  if (!kid || !iss || !p8) return null;
  if (apnsJwt && Date.now() - apnsJwt.at < 45 * 60_000) return apnsJwt.token;
  const key = await crypto.subtle.importKey("pkcs8", pemToDer(p8), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const unsigned = `${b64urlJson({ alg: "ES256", kid })}.${b64urlJson({ iss, iat: Math.floor(Date.now() / 1000) })}`;
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, enc.encode(unsigned));
  apnsJwt = { at: Date.now(), token: `${unsigned}.${b64url(sig)}` };
  return apnsJwt.token;
}

function apnsPayload(m: Msg) {
  if (m.kind === "rate_us") return { aps: { "content-available": 1 }, curion: { type: "rate_us", id: m.id } };
  return {
    aps: { alert: { title: m.title, body: m.body }, sound: "default" },
    curion: { type: m.kind, id: m.id },
  };
}

async function apnsSendOnce(host: string, jwt: string, token: string, m: Msg) {
  const silent = m.kind === "rate_us";
  const r = await fetch(`https://${host}/3/device/${token}`, {
    signal: AbortSignal.timeout(15_000),
    method: "POST",
    headers: {
      authorization: `bearer ${jwt}`,
      "apns-topic": IOS_TOPIC,
      "apns-push-type": silent ? "background" : "alert",
      "apns-priority": silent ? "5" : "10",
      "apns-expiration": String(Math.floor(Date.now() / 1000) + 3 * 24 * 3600),
      "content-type": "application/json",
    },
    body: JSON.stringify(apnsPayload(m)),
  });
  let reason = "";
  if (r.status !== 200) { try { reason = (await r.json()).reason ?? ""; } catch { /* empty */ } }
  else await r.body?.cancel();
  return { status: r.status, reason };
}

/** Production first; tokens from Xcode/TestFlight-dev builds live on the sandbox. */
async function sendIOS(jwt: string, token: string, m: Msg): Promise<Outcome> {
  try {
    let res = await apnsSendOnce("api.push.apple.com", jwt, token, m);
    if (res.status === 200) return "ok";
    if (res.status === 400 && res.reason === "BadDeviceToken") {
      res = await apnsSendOnce("api.sandbox.push.apple.com", jwt, token, m);
      if (res.status === 200) return "ok";
      if (res.reason === "BadDeviceToken") return "dead";
    }
    if (res.status === 410 || res.reason === "Unregistered" || res.reason === "DeviceTokenNotForTopic") return "dead";
    console.error("apns", res.status, res.reason);
    return "fail";
  } catch (e) { console.error("apns error", String(e)); return "fail"; }
}

// ---- FCM HTTP v1 (service-account OAuth, RS256) -------------------------------
let fcmAuth: { at: number; token: string; project: string } | null = null;
async function fcmAccess(): Promise<{ token: string; project: string } | null> {
  const raw = Deno.env.get("FCM_SERVICE_ACCOUNT");
  if (!raw) return null;
  if (fcmAuth && Date.now() - fcmAuth.at < 45 * 60_000) return fcmAuth;
  const sa = JSON.parse(raw) as { client_email: string; private_key: string; project_id: string };
  const now = Math.floor(Date.now() / 1000);
  const unsigned = `${b64urlJson({ alg: "RS256", typ: "JWT" })}.${b64urlJson({
    iss: sa.client_email, scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token", iat: now, exp: now + 3600,
  })}`;
  const key = await crypto.subtle.importKey("pkcs8", pemToDer(sa.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, enc.encode(unsigned));
  const r = await fetch("https://oauth2.googleapis.com/token", {
    signal: AbortSignal.timeout(15_000),
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: `${unsigned}.${b64url(sig)}` }),
  });
  if (!r.ok) { console.error("fcm oauth", r.status, await r.text()); return null; }
  const { access_token } = await r.json();
  fcmAuth = { at: Date.now(), token: access_token, project: sa.project_id };
  return fcmAuth;
}

async function sendAndroid(auth: { token: string; project: string }, token: string, m: Msg): Promise<Outcome> {
  const data: Record<string, string> = { type: m.kind, id: m.id };
  const message: Record<string, unknown> = { token, data, android: { priority: "HIGH", ttl: "259200s" } };
  if (m.kind !== "rate_us") {
    data.title = m.title; data.body = m.body;
    message.notification = { title: m.title, body: m.body };
    (message.android as Record<string, unknown>).notification = {
      channel_id: "curion_announcements", icon: "ic_stat_curion", color: "#E3A23E",
    };
  }
  try {
    const r = await fetch(`https://fcm.googleapis.com/v1/projects/${auth.project}/messages:send`, {
      signal: AbortSignal.timeout(15_000),
      method: "POST",
      headers: { authorization: `Bearer ${auth.token}`, "content-type": "application/json" },
      body: JSON.stringify({ message }),
    });
    if (r.ok) { await r.body?.cancel(); return "ok"; }
    const err = await r.json().catch(() => ({}));
    const code = (err?.error?.details ?? []).map((d: { errorCode?: string }) => d.errorCode).join(",");
    if (r.status === 404 || code.includes("UNREGISTERED")) return "dead";
    if (r.status === 400 && String(err?.error?.message ?? "").toLowerCase().includes("registration token")) return "dead";
    console.error("fcm", r.status, code, err?.error?.message);
    return "fail";
  } catch (e) { console.error("fcm error", String(e)); return "fail"; }
}

// ---- pool ----------------------------------------------------------------------
async function pool<T>(items: T[], n: number, fn: (t: T) => Promise<void>) {
  let i = 0;
  await Promise.all(Array.from({ length: Math.min(n, items.length) }, async () => {
    while (i < items.length) await fn(items[i++]);
  }));
}

// ---- handler -------------------------------------------------------------------
Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL")!;
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY")!;
  const db = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });

  // Admin only.
  const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const { data: u } = await createClient(url, anonKey).auth.getUser(jwt);
  const uid = u?.user?.id;
  if (!uid) return json({ error: "unauthorized" }, 401);
  const { data: adm } = await db.from("admins").select("id").eq("id", uid).maybeSingle();
  if (!adm) return json({ error: "forbidden" }, 403);

  // Validate input.
  let input: { kind?: string; title?: string; body?: string; test?: boolean };
  try { input = await req.json(); } catch { return json({ error: "bad_json" }, 400); }
  const kind = input.kind as Kind;
  if (!["custom", "update", "rate_us"].includes(kind)) return json({ error: "bad_kind" }, 400);
  const title = String(input.title ?? "").trim().slice(0, 80);
  const body = String(input.body ?? "").trim().slice(0, 240);
  if (kind !== "rate_us" && (!title || !body)) return json({ error: "title_and_body_required" }, 400);
  const test = input.test === true;

  // Recipients.
  // Deterministic paging: .range() without ORDER BY can skip or repeat rows between
  // pages; ordering by the primary key makes every page stable.
  let q = db.from("devices").select("id, apns_token, platform").order("id", { ascending: true });
  if (test) {
    const { data: admins } = await db.from("admins").select("id");
    q = q.in("user_id", (admins ?? []).map((a: { id: string }) => a.id));
  }
  const devices: Device[] = [];
  for (let from = 0; ; from += 1000) {
    const { data, error } = await q.range(from, from + 999);
    if (error) return json({ error: "devices_query", message: error.message }, 500);
    devices.push(...(data as Device[]));
    if (!data || data.length < 1000) break;
  }

  // Log the broadcast first so rate-us shows even for phones we can't reach.
  const { data: row, error: insErr } = await db.from("broadcasts")
    .insert({ kind, title: title || null, body: body || null, test_only: test, created_by: uid })
    .select("id").single();
  if (insErr) return json({ error: "log_failed", message: insErr.message }, 500);
  const msg: Msg = { kind, id: row.id, title, body };

  const apns = await apnsToken().catch((e) => { console.error("apns key", String(e)); return null; });
  const fcm = await fcmAccess().catch((e) => { console.error("fcm key", String(e)); return null; });

  let sent = 0, failed = 0;
  const dead: string[] = [];
  const counts = { ios: 0, android: 0 };
  await pool(devices, CONCURRENCY, async (d) => {
    const isAndroid = d.platform === "android";
    if (isAndroid ? !fcm : !apns) return;            // platform not configured → skipped
    counts[isAndroid ? "android" : "ios"]++;
    const r = isAndroid ? await sendAndroid(fcm!, d.apns_token, msg) : await sendIOS(apns!, d.apns_token, msg);
    if (r === "ok") sent++; else { failed++; if (r === "dead") dead.push(d.id); }
  });

  // Clean up tokens the stores say are gone (uninstalled apps).
  for (let i = 0; i < dead.length; i += 200) {
    await db.from("devices").delete().in("id", dead.slice(i, i + 200));
  }
  await db.from("broadcasts").update({ sent, failed, removed: dead.length }).eq("id", row.id);

  return json({
    id: row.id, kind, test, sent, failed, removed: dead.length,
    targeted: devices.length, ios: counts.ios, android: counts.android,
    iosConfigured: !!apns, androidConfigured: !!fcm,
  });
});
