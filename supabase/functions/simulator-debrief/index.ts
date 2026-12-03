// Edge Function: "simulator-debrief" — the educational mentor. Runs AFTER the
// deterministic score is fixed (grade_simulator_encounter). A reasoning model
// (Gemini, reusing the existing key) is given the ground truth + event log +
// scores and writes the explanation. It CANNOT change the number.
//
// Body: { encounter_id }
// Secrets: GEMINI_API_KEY (+ optional GEMINI_MODEL); SUPABASE_* injected.

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { creditGate, chargeCredits, insufficientCredits, geminiSpend } from "../_shared/credits.ts";

const MODEL = Deno.env.get("GEMINI_MODEL") ?? "gemini-2.0-flash";
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const asUser = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await asUser.auth.getUser(token);
  if (!userData?.user) return json({ error: "Please sign in." }, 401);

  let body: { encounter_id?: string };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  if (!body.encounter_id) return json({ error: "missing encounter_id" }, 400);

  // Ownership + the already-computed score (deterministic; not editable here).
  const { data: enc } = await asUser.from("simulator_encounters")
    .select("id, case_id, score, debrief").eq("id", body.encounter_id).maybeSingle();
  if (!enc) return json({ error: "not your encounter" }, 403);
  if (enc.debrief) return json({ debrief: enc.debrief });           // cached
  if (!enc.score) return json({ error: "grade the encounter first" }, 409);

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data: caseRow } = await admin.from("simulator_cases")
    .select("title, truth, rubric").eq("id", enc.case_id).maybeSingle();
  const { data: events } = await admin.from("simulator_encounter_events")
    .select("event_type, interpreted_intent, tool_result, score_delta").eq("encounter_id", body.encounter_id).order("id");

  const key = Deno.env.get("GEMINI_API_KEY");
  if (!key) return json({ error: "Debrief is not configured on the server." }, 503);

  // AI credits (free for a non-Pro user's free case).
  const gate = await creditGate(admin, userData.user.id, enc.case_id);
  if (!gate.allowed) return insufficientCredits();

  const prompt = [
    "You are the Cortex clinical mentor. A trainee just finished a simulated patient encounter.",
    "Write a concise, encouraging but honest debrief. Use short sections and bullet points.",
    "Cover: (1) what they did well, (2) what they missed, (3) why the missed items mattered,",
    "(4) why the key investigation was important, (5) why the diagnosis fits, (6) why the treatment was appropriate.",
    "This is education only — not advice for a real patient. Do NOT restate or change the numeric scores.",
    "",
    `CASE: ${caseRow?.title}`,
    `GROUND TRUTH: ${JSON.stringify(caseRow?.truth)}`,
    `SCORING RUBRIC: ${JSON.stringify(caseRow?.rubric)}`,
    `DETERMINISTIC SCORE (fixed): ${JSON.stringify(enc.score)}`,
    `LEARNER EVENT LOG: ${JSON.stringify(events)}`,
  ].join("\n");

  const res = await fetch(
    `https://generativelanguage.googleapis.com/v1beta/models/${MODEL}:generateContent?key=${key}`,
    { method: "POST", headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ contents: [{ role: "user", parts: [{ text: prompt }] }],
        generationConfig: { temperature: 0.4, maxOutputTokens: 900 } }) });
  if (!res.ok) { console.error("gemini debrief", res.status, await res.text());
    return json({ error: "Couldn't generate the debrief. Please try again." }, 502); }
  const data = await res.json();
  if (gate.charge) await chargeCredits(admin, userData.user.id, "debrief", { extra: geminiSpend(MODEL, data) }, body.encounter_id);
  const text = (data.candidates?.[0]?.content?.parts ?? []).map((p: { text?: string }) => p.text ?? "").join("").trim();
  if (!text) return json({ error: "Empty debrief." }, 502);

  await admin.from("simulator_encounters").update({ debrief: text }).eq("id", body.encounter_id);
  return json({ debrief: text });
});
