// =============================================================================
// Curion — "Your case is ready" push to ONE player's devices (APNs + FCM).
// Same transport as send-push (token-auth APNs, FCM HTTP v1) — a separate copy so
// the live broadcast function is untouched. Never throws: a failed push must not
// fail the case. Payload type "user_case" → the app opens My cases.
// =============================================================================

import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

const IOS_TOPIC = "com.docriddles.cortex";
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

async function apnsJwt(): Promise<string | null> {
  const kid = Deno.env.get("APNS_KEY_ID"), iss = Deno.env.get("APNS_TEAM_ID"), p8 = Deno.env.get("APNS_PRIVATE_KEY");
  if (!kid || !iss || !p8) return null;
  const key = await crypto.subtle.importKey("pkcs8", pemToDer(p8), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const unsigned = `${b64urlJson({ alg: "ES256", kid })}.${b64urlJson({ iss, iat: Math.floor(Date.now() / 1000) })}`;
  const sig = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, enc.encode(unsigned));
  return `${unsigned}.${b64url(sig)}`;
}

async function fcmAccess(): Promise<{ token: string; project: string } | null> {
  const raw = Deno.env.get("FCM_SERVICE_ACCOUNT");
  if (!raw) return null;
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
    signal: AbortSignal.timeout(15_000), method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: `${unsigned}.${b64url(sig)}` }),
  });
  if (!r.ok) return null;
  const { access_token } = await r.json();
  return { token: access_token, project: sa.project_id };
}

async function apnsSend(host: string, jwt: string, token: string, payload: unknown): Promise<number> {
  const r = await fetch(`https://${host}/3/device/${token}`, {
    signal: AbortSignal.timeout(15_000), method: "POST",
    headers: {
      authorization: `bearer ${jwt}`, "apns-topic": IOS_TOPIC, "apns-push-type": "alert", "apns-priority": "10",
      "apns-expiration": String(Math.floor(Date.now() / 1000) + 24 * 3600), "content-type": "application/json",
    },
    body: JSON.stringify(payload),
  });
  let reason = "";
  if (r.status !== 200) { try { reason = (await r.json()).reason ?? ""; } catch { /* empty */ } } else await r.body?.cancel();
  return r.status === 400 && reason === "BadDeviceToken" ? -1 : r.status;
}

export async function pushToUser(service: SupabaseClient, userId: string,
                                 m: { title: string; body: string; id: string }): Promise<void> {
  try {
    const { data } = await service.from("devices").select("apns_token, platform").eq("user_id", userId).limit(10);
    const devices = (data ?? []).filter((d) => d.apns_token);
    if (!devices.length) return;
    const ios = devices.filter((d) => d.platform !== "android");
    const android = devices.filter((d) => d.platform === "android");
    if (ios.length) {
      const jwt = await apnsJwt();
      if (jwt) {
        const payload = { aps: { alert: { title: m.title, body: m.body }, sound: "default" }, curion: { type: "user_case", id: m.id } };
        await Promise.all(ios.map(async (d) => {
          const s = await apnsSend("api.push.apple.com", jwt, d.apns_token, payload);
          if (s === -1) await apnsSend("api.sandbox.push.apple.com", jwt, d.apns_token, payload);
        }));
      }
    }
    if (android.length) {
      const auth = await fcmAccess();
      if (auth) {
        await Promise.all(android.map((d) => fetch(`https://fcm.googleapis.com/v1/projects/${auth.project}/messages:send`, {
          signal: AbortSignal.timeout(15_000), method: "POST",
          headers: { authorization: `Bearer ${auth.token}`, "content-type": "application/json" },
          body: JSON.stringify({ message: {
            token: d.apns_token,
            data: { type: "user_case", id: m.id, title: m.title, body: m.body },
            notification: { title: m.title, body: m.body },
            android: { priority: "HIGH", ttl: "86400s",
                       notification: { channel_id: "curion_announcements", icon: "ic_stat_curion", color: "#E3A23E" } },
          } }),
        }).then((r) => r.body?.cancel()).catch(() => {})));
      }
    }
  } catch (e) {
    console.error("user_case push", String(e));
  }
}
