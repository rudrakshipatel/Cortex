// Edge Function: "simulator-realtime-session" — mints a SHORT-LIVED OpenAI
// Realtime credential for one voice-history encounter. The permanent OpenAI key
// never leaves the server (mirrors ask-ai's handling of GEMINI_API_KEY).
//
// Flow: app sends { case_id, encounter_id } + its Supabase JWT →
//   verify user → assert Pro → assert the encounter is theirs →
//   build a case-scoped Realtime session (personality + strict guardrails +
//   the history tool schema) → return the ephemeral client secret only.
//
// Required secrets:
//   OPENAI_API_KEY            – server-side OpenAI key (NEVER shipped)
//   OPENAI_REALTIME_MODEL     – optional, default "gpt-realtime-2.1"
//   SUPABASE_URL / SUPABASE_ANON_KEY injected automatically.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const MODEL = Deno.env.get("OPENAI_REALTIME_MODEL") ?? "gpt-realtime";
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

// The read-only history/state tools the patient may use. Exam / investigations /
// diagnosis / treatment are NOT here — they are structured, server-scored steps,
// so their answers never enter the voice layer. No tool returns a diagnosis.
const TOOLS = [
  { type: "function", name: "get_history_information",
    description: "Retrieve one predetermined history fact the patient can disclose when asked.",
    parameters: { type: "object", required: ["domain"], properties: { domain: { type: "string",
      enum: ["onset","location","character","radiation","severity","timing","aggravating","relieving"] } } } },
  { type: "function", name: "get_associated_symptoms", description: "Associated symptoms the patient has noticed.", parameters: { type: "object", properties: {} } },
  { type: "function", name: "get_past_medical_history", description: "The patient's past medical history.", parameters: { type: "object", properties: {} } },
  { type: "function", name: "get_medication_history", description: "The patient's current medications.", parameters: { type: "object", properties: {} } },
  { type: "function", name: "get_allergies", description: "The patient's drug allergies.", parameters: { type: "object", properties: {} } },
  { type: "function", name: "get_family_history", description: "The patient's family history.", parameters: { type: "object", properties: {} } },
  { type: "function", name: "get_social_history",
    description: "A social-history topic (smoking, alcohol, occupation, etc.).",
    parameters: { type: "object", properties: { topic: { type: "string" } } } },
  { type: "function", name: "get_current_patient_state",
    description: "The patient's current mood/feelings, personality-appropriate. Never a diagnosis.",
    parameters: { type: "object", properties: {} } },
];

function instructions(intro: Record<string, unknown>): string {
  const p = (intro.patient ?? {}) as Record<string, unknown>;
  const per = (intro.personality ?? {}) as Record<string, string>;
  return [
    `You are role-playing a real patient in a clinical simulation. You ARE the patient — not an assistant, not a narrator.`,
    `Your name is ${p.name}, a ${p.age}-year-old ${p.sex}. Your reason for coming in: "${intro.chief_complaint}".`,
    `Personality — anxiety: ${per.anxiety}; cooperation: ${per.cooperation}; talkativeness: ${per.talkativeness}; health literacy: ${per.health_literacy}. Stay in character consistently.`,
    ``,
    `HARD RULES:`,
    `1. Speak naturally, briefly, like a real patient. Do NOT volunteer information the doctor hasn't asked for. If they don't ask about medications, don't mention them.`,
    `2. NEVER state, name, hint at, or suggest a diagnosis, and never tell the doctor what test to order. If asked "what's wrong with me?", answer in character (e.g. worried, unsure) using get_current_patient_state — never a medical diagnosis.`,
    `3. Only reveal a fact after retrieving it with the matching tool. Do not invent clinical facts, numbers, or history. If a tool has no answer, say you're not sure.`,
    `4. Low health literacy means lay language ("the little white tablet"), not drug names.`,
    `5. Keep responses short unless the question genuinely needs detail. Allow the doctor to interrupt you.`,
  ].join("\n");
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await supabase.auth.getUser(token);
  if (!userData?.user) return json({ error: "Please sign in." }, 401);

  let payload: { case_id?: string; encounter_id?: string };
  try { payload = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  if (!payload.encounter_id || !payload.case_id) return json({ error: "missing ids" }, 400);

  // RLS ensures the row exists only if it's this user's encounter for this case.
  const { data: enc } = await supabase.from("simulator_encounters")
    .select("id, case_id").eq("id", payload.encounter_id).eq("case_id", payload.case_id).maybeSingle();
  if (!enc) return json({ error: "encounter not found" }, 404);

  // Fetch intro (safe metadata) via the Pro-gated RPC — also re-checks Pro server-side.
  const { data: cases, error: rpcErr } = await supabase.rpc("get_simulator_cases");
  if (rpcErr) return json({ error: rpcErr.message === "pro_required" ? "pro_required" : "server" },
    rpcErr.message === "pro_required" ? 403 : 500);
  const theCase = (cases as Array<Record<string, unknown>>).find((c) => c.id === payload.case_id);
  if (!theCase) return json({ error: "case not found" }, 404);
  const intro = theCase.intro as Record<string, unknown>;

  const key = Deno.env.get("OPENAI_API_KEY");
  if (!key) return json({ error: "Realtime is not configured on the server." }, 503);

  // Mint an ephemeral Realtime client secret scoped to this patient. (GA API:
  // POST /v1/realtime/client_secrets with a nested `session` object; the older
  // /v1/realtime/sessions flat shape is gone.)
  const res = await fetch("https://api.openai.com/v1/realtime/client_secrets", {
    method: "POST",
    headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
    body: JSON.stringify({
      session: {
        type: "realtime",
        model: MODEL,
        instructions: instructions(intro),
        tools: TOOLS,
        tool_choice: "auto",
        audio: {
          input: {
            transcription: { model: "whisper-1" },
            turn_detection: { type: "server_vad", threshold: 0.5, silence_duration_ms: 500 },
          },
          output: { voice: "alloy" },
        },
      },
    }),
  });
  if (!res.ok) {
    const detail = await res.text();
    console.error("openai realtime", res.status, detail);
    // TEMP: surface the OpenAI error to the client to diagnose the voice setup.
    return json({ error: `OpenAI ${res.status} (model ${MODEL}): ${detail.slice(0, 400)}` }, 502);
  }
  const data = await res.json();

  return json({
    model: MODEL,
    // Ephemeral, short-lived client secret — safe to hand the device for WebRTC SDP.
    // GA returns { value: "ek_…", expires_at, session: {…} }; keep the app's
    // existing { value, expires_at } shape.
    client_secret: { value: data.value, expires_at: data.expires_at },
    session_id: data.session?.id ?? "",
  });
});
