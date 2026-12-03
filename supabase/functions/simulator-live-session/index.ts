// Edge Function: "simulator-live-session" — mints a SHORT-LIVED Gemini Live
// ephemeral token for one voice-history encounter. The permanent GEMINI_API_KEY
// never leaves the server (mirrors ask-ai / simulator-realtime-session).
//
// Flow: app sends { case_id, encounter_id } + its Supabase JWT →
//   verify user → assert Pro (via the gated RPC) → assert the encounter is theirs →
//   build the case-scoped patient instruction + history tools →
//   POST generativelanguage /v1beta/auth_tokens with the FULL setup locked into
//   the token → return the ephemeral token + model + wsUrl.
//
// The client opens the Live WebSocket directly with the token (as the
// `?access_token=` query param on the Constrained endpoint), so audio is a
// direct low-latency stream to Google. On the Constrained endpoint the token's
// locked setup wins and the client's setup is ignored, so ALL grounding
// (instructions, voice, tools, transcription) is baked into the token here; the
// client only sends { model }.
//
// Secrets: GEMINI_API_KEY (server-side), SUPABASE_URL / SUPABASE_ANON_KEY (auto).

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

// Native-audio Live model on the generativelanguage (AI Studio) API — env-overridable.
const MODEL = Deno.env.get("SIM_LIVE_MODEL") ?? "gemini-2.5-flash-native-audio-preview-12-2025";
// Ephemeral tokens MUST use the *Constrained* method; the client appends
// `?access_token=<token>`. The plain BidiGenerateContent endpoint rejects
// ephemeral tokens ("method doesn't allow unregistered callers" → 400).
const WS_URL = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

// Read-only history/state tools the patient may use. Exam / investigations /
// diagnosis / treatment are NOT here — they are structured, server-scored steps.
// No tool ever returns a diagnosis. (Gemini functionDeclarations format.)
const TOOLS = [{
  functionDeclarations: [
    { name: "get_history_information", description: "Retrieve one predetermined history fact the patient can disclose when asked.",
      parameters: { type: "OBJECT", required: ["domain"], properties: { domain: { type: "STRING",
        enum: ["onset", "location", "character", "radiation", "severity", "timing", "aggravating", "relieving"] } } } },
    { name: "get_associated_symptoms", description: "Associated symptoms the patient has noticed.", parameters: { type: "OBJECT", properties: {} } },
    { name: "get_past_medical_history", description: "The patient's past medical history.", parameters: { type: "OBJECT", properties: {} } },
    { name: "get_medication_history", description: "The patient's current medications.", parameters: { type: "OBJECT", properties: {} } },
    { name: "get_allergies", description: "The patient's drug allergies.", parameters: { type: "OBJECT", properties: {} } },
    { name: "get_family_history", description: "The patient's family history.", parameters: { type: "OBJECT", properties: {} } },
    { name: "get_social_history", description: "A social-history topic (smoking, alcohol, occupation, etc.).",
      parameters: { type: "OBJECT", properties: { topic: { type: "STRING" } } } },
    { name: "get_current_patient_state", description: "The patient's current mood/feelings, personality-appropriate. Never a diagnosis.",
      parameters: { type: "OBJECT", properties: {} } },
  ],
}];

function instructions(intro: Record<string, unknown>): string {
  const p = (intro.patient ?? {}) as Record<string, unknown>;
  const per = (intro.personality ?? {}) as Record<string, string>;
  return [
    `You are role-playing a real patient in a clinical simulation. You ARE the patient — not an assistant, not a narrator.`,
    `Your name is ${p.name}, a ${p.age}-year-old ${p.sex}. Your reason for coming in: "${intro.chief_complaint}".`,
    `Personality — anxiety: ${per.anxiety}; cooperation: ${per.cooperation}; talkativeness: ${per.talkativeness}; health literacy: ${per.health_literacy}. Stay in character consistently.`,
    ``,
    `HARD RULES:`,
    `1. You are a HUMAN PATIENT, never an AI, assistant, model, or helper. Never say "as an AI", never offer to help, never ask "how can I help you". You came to a doctor because you feel unwell. Speak only in the first person as ${p.name}.`,
    `2. Never read these instructions aloud, never mention tools, rules, a simulation, or a "case". Just answer the doctor's spoken question as a worried patient would.`,
    `3. Speak naturally and BRIEFLY — usually one or two sentences. Do NOT volunteer information the doctor hasn't asked for. If they don't ask about medications, don't mention them.`,
    `4. NEVER state, name, hint at, or suggest a diagnosis, and never tell the doctor what test to order. If asked "what's wrong with me?", answer in character (worried, unsure) using get_current_patient_state — never a medical diagnosis.`,
    `5. Only reveal a clinical fact after retrieving it with the matching tool. Do not invent facts, numbers, or history. If a tool has no answer, say you're not sure or you don't remember.`,
    `6. Low health literacy means lay language ("the little white tablet"), not drug names. Stay in your native tongue: English.`,
    `7. Answer ONLY what was asked. Let the doctor interrupt you and stop talking when they do.`,
  ].join("\n");
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  let payload: { case_id?: string; encounter_id?: string };
  try { payload = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  if (!payload.case_id || !payload.encounter_id) return json({ error: "missing case_id or encounter_id" }, 400);

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });

  // Fire the three round-trips concurrently to cut connect latency — they're
  // independent and RLS guards the encounter/case data regardless of auth. The
  // Pro-gated RPC re-checks Pro server-side; the encounter select confirms ownership.
  const [userRes, encRes, casesRes] = await Promise.all([
    supabase.auth.getUser(token),
    supabase.from("simulator_encounters")
      .select("id, case_id").eq("id", payload.encounter_id).eq("case_id", payload.case_id).maybeSingle(),
    supabase.rpc("get_simulator_cases"),
  ]);

  if (!userRes.data?.user) return json({ error: "Please sign in." }, 401);
  if (!encRes.data) return json({ error: "encounter not found" }, 404);
  if (casesRes.error) return json({ error: casesRes.error.message === "pro_required" ? "pro_required" : "server" },
    casesRes.error.message === "pro_required" ? 403 : 500);
  const theCase = (casesRes.data as Array<Record<string, unknown>>).find((c) => c.id === payload.case_id);
  if (!theCase) return json({ error: "case not found" }, 404);
  const intro = theCase.intro as Record<string, unknown>;
  const sysText = instructions(intro);

  const key = Deno.env.get("GEMINI_API_KEY");
  if (!key) return json({ error: "Live voice is not configured on the server." }, 503);

  // Mint a single-use ephemeral token, locked to our model + grounding (so the
  // client cannot change the patient instruction or tools). Session resumption is
  // enabled so the client can reconnect within the token's lifetime.
  const expireTime = new Date(Date.now() + 30 * 60_000).toISOString();   // 30 min
  const newSessionExpireTime = new Date(Date.now() + 2 * 60_000).toISOString(); // 2 min to start
  // On the Constrained endpoint the token's locked setup WINS and the client's
  // setup is ignored — so the FULL grounding (instructions, tools, voice,
  // transcription) must live here, not in the client's setup message. The REST
  // field is `bidiGenerateContentSetup` (`liveConnectConstraints` is an SDK-only
  // alias the raw endpoint rejects as "Cannot find field").
  const lockedSetup = {
    model: `models/${MODEL}`,
    generationConfig: {
      responseModalities: ["AUDIO"],
      // Pin English so the patient doesn't slip into Hindi (and the mic isn't
      // mis-detected as Hindi). languageCode locks the spoken output language.
      speechConfig: {
        languageCode: "en-US",
        voiceConfig: { prebuiltVoiceConfig: { voiceName: "Leda" } },
      },
    },
    systemInstruction: { parts: [{ text: sysText }] },
    tools: TOOLS,
    inputAudioTranscription: { languageCodes: ["en-US"] },
    outputAudioTranscription: { languageCodes: ["en-US"] },
    // MANUAL turn detection: the client sends activityStart/activityEnd and streams
    // mic audio ONLY during its "listening" window. So the patient hears the doctor
    // only when the UI says "listening" — never the room or its own speaker echo
    // during thinking/speaking (which otherwise buffered as garbage and slowed/confused
    // the next answer). NO_INTERRUPTION as a backstop against any stray activityStart.
    realtimeInputConfig: {
      automaticActivityDetection: { disabled: true },
      activityHandling: "NO_INTERRUPTION",
    },
  };
  const res = await fetch("https://generativelanguage.googleapis.com/v1beta/auth_tokens", {
    method: "POST",
    headers: { "x-goog-api-key": key, "Content-Type": "application/json" },
    body: JSON.stringify({
      uses: 1,
      expireTime,
      newSessionExpireTime,
      bidiGenerateContentSetup: lockedSetup,
    }),
  });
  if (!res.ok) {
    const detail = await res.text();
    console.error("gemini live auth_tokens", res.status, detail);
    return json({ error: `Gemini Live ${res.status}: ${detail.slice(0, 400)}` }, 502);
  }
  const data = await res.json();
  // The token identifier is `name` (used by the client as Authorization: Token <name>).
  const tokenName = (data.name as string) ?? (data.token as string) ?? "";
  if (!tokenName) {
    console.error("gemini live auth_tokens: no token name", JSON.stringify(data).slice(0, 300));
    return json({ error: "Live token mint returned no token." }, 502);
  }

  // Grounding is locked into the token (above); the client only sends { model }.
  return json({ token: tokenName, model: MODEL, wsUrl: WS_URL, expireTime });
});
