// Edge Function: "elevenlabs-stt-token" — mints a SHORT-LIVED single-use token for
// ElevenLabs Scribe v2 Realtime STT. The permanent ELEVENLABS_API_KEY never leaves
// the server; the client uses this token (15-min, single-use) as the `token` query
// param on the realtime STT WebSocket.
//
// Flow: app sends its Supabase JWT → verify user → POST ElevenLabs single-use-token →
//   return { token }.
//
// Secrets: ELEVENLABS_API_KEY (server-side), SUPABASE_URL / SUPABASE_ANON_KEY (auto).

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { creditGate, insufficientCredits } from "../_shared/credits.ts";
import { hasRecentEncounter, dailyCap } from "../_shared/limits.ts";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${jwt}` } } });
  const { data: userData } = await supabase.auth.getUser(jwt);
  if (!userData?.user) return json({ error: "Please sign in." }, 401);

  // AI credits: the realtime STT itself is billed per turn by simulator-voice (the
  // client reports the seconds it streamed); here we only refuse an empty balance.
  // Body (optional): { case_id } — lets a non-Pro user's free case through.
  let caseId: string | null = null;
  try { caseId = (await req.json())?.case_id ?? null; } catch { /* no body */ }
  const service = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const gate = await creditGate(service, userData.user.id, caseId);
  if (!gate.allowed) return insufficientCredits();
  // Live transcription is only for the simulator: refuse callers who aren't playing a case.
  if (!(await hasRecentEncounter(service, userData.user.id))) return json({ error: "Start a simulator case first." }, 403);
  const capped = await dailyCap(service, userData.user.id, "elevenlabs-stt-token");
  if (capped) return capped;

  const key = Deno.env.get("ELEVENLABS_API_KEY");
  if (!key) return json({ error: "Live transcription isn't configured on the server." }, 503);

  // token_type is a path param; no body needed. Token expires in 15 min, single-use.
  const res = await fetch("https://api.elevenlabs.io/v1/single-use-token/realtime_scribe", {
    signal: AbortSignal.timeout(10_000),
    method: "POST",
    headers: { "xi-api-key": key },
  });
  if (!res.ok) {
    const detail = await res.text();
    console.error("elevenlabs stt token", res.status, detail);
    return json({ error: "Live transcription is unavailable right now. Please try again." }, 502);
  }
  const data = await res.json();
  const token = (data?.token as string) ?? "";
  if (!token) {
    console.error("elevenlabs stt token: no token", JSON.stringify(data).slice(0, 200));
    return json({ error: "Live transcription token mint returned no token." }, 502);
  }
  return json({ token });
});
