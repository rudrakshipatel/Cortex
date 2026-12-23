// Edge Function: "amc-stt-token" — AMC exam mode's own short-lived ElevenLabs
// Scribe realtime STT token. A SEPARATE function on purpose: the simulator's
// elevenlabs-stt-token stays exactly as the live app uses it.
//
// POST { station_id } (Supabase JWT) → { token }
// Gate: exam mode is Pro only (403 pro_required) — the free station is typing
// only (403 voice_pro_only); with credits on, the same
// balance check as the simulator (402 insufficient_credits); the caller must have
// started an AMC station in the last 24 h; per-user daily AI cap.
// Secrets: ELEVENLABS_API_KEY (server-side only — never returned).

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { insufficientCredits } from "../_shared/credits.ts";
import { dailyCap, hasRecentAmcAttempt } from "../_shared/limits.ts";
import { amcCreditGate, proRequiredResponse } from "../_shared/amc/store.ts";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${jwt}` } } });
  const { data: userData } = await supabase.auth.getUser(jwt);
  const uid = userData?.user?.id;
  if (!uid) return json({ error: "Please sign in." }, 401);

  let stationId: string | null = null;
  try { stationId = (await req.json())?.station_id ?? null; } catch { /* no body */ }
  if (!stationId) return json({ error: "station_id required" }, 400);

  const service = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const gate = await amcCreditGate(service, uid, stationId);
  if (gate.proRequired) return proRequiredResponse();
  // The free station is typing only: voice is part of Pro.
  if (gate.free) return json({ error: "voice_pro_only", message: "Talking to the patient is part of Curion Pro. Type your questions instead." }, 403);
  if (!gate.allowed) return insufficientCredits();
  if (!(await hasRecentAmcAttempt(service, uid))) return json({ error: "Start an AMC station first." }, 403);
  const capped = await dailyCap(service, uid, "amc-stt-token");
  if (capped) return capped;

  const key = Deno.env.get("ELEVENLABS_API_KEY");
  if (!key) return json({ error: "Live transcription isn't configured on the server." }, 503);

  const res = await fetch("https://api.elevenlabs.io/v1/single-use-token/realtime_scribe", {
    signal: AbortSignal.timeout(10_000),
    method: "POST",
    headers: { "xi-api-key": key },
  });
  if (!res.ok) {
    console.error("amc stt token", res.status, (await res.text()).slice(0, 200));
    return json({ error: "Live transcription is unavailable right now. Please try again." }, 502);
  }
  const token = ((await res.json())?.token as string) ?? "";
  if (!token) return json({ error: "Live transcription token mint returned no token." }, 502);
  return json({ token });
});
