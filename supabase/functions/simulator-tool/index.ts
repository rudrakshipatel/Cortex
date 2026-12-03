// Edge Function: "simulator-tool" — resolves a Realtime history tool call against
// the case ground truth, logs the elicitation as an encounter event (for scoring),
// and returns ONLY the fact the patient may disclose. Never returns a diagnosis.
//
// The device (WebRTC relay) forwards the model's function call here; the answer
// key (truth) lives server-side and is read with the service role, one fact at a
// time — never shipped to the client wholesale.
//
// Body: { encounter_id, tool, args }
// Secrets: SUPABASE_URL / SUPABASE_ANON_KEY / SUPABASE_SERVICE_ROLE_KEY (auto).

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

// tool → (rubric intent name, resolver against truth)
function resolve(tool: string, args: Record<string, unknown>, truth: Record<string, any>):
  { intent: string; text: string } {
  switch (tool) {
    case "get_history_information": {
      const d = String(args.domain ?? "");
      return { intent: d, text: truth?.history?.[d] ?? "I'm not sure about that." };
    }
    case "get_associated_symptoms":
      return { intent: "associated_symptoms", text: truth?.associated_symptoms ?? "Nothing else that I've noticed." };
    case "get_past_medical_history":
      return { intent: "past_medical_history", text: truth?.past_medical_history ?? "I've been generally well." };
    case "get_medication_history":
      return { intent: "medications", text: truth?.medications ?? "I don't take any regular medicines." };
    case "get_allergies":
      return { intent: "allergies", text: truth?.allergies ?? "No allergies that I know of." };
    case "get_family_history":
      return { intent: "family_history", text: truth?.family_history ?? "Nothing that runs in the family." };
    case "get_social_history": {
      const t = String(args.topic ?? "");
      const sh = truth?.social_history ?? {};
      return { intent: "social_history", text: t && sh[t] ? sh[t] : Object.values(sh).join(" ") || "Nothing unusual." };
    }
    case "get_current_patient_state":
      return { intent: "current_state", text: "I don't really know what's wrong, doctor — I'm just worried it might be something serious." };
    default:
      return { intent: tool, text: "I'm not sure about that." };
  }
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const asUser = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await asUser.auth.getUser(token);
  if (!userData?.user) return json({ error: "Please sign in." }, 401);

  let body: { encounter_id?: string; tool?: string; args?: Record<string, unknown> };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  if (!body.encounter_id || !body.tool) return json({ error: "missing fields" }, 400);

  // Ownership check via RLS (user-scoped client): row exists only if it's theirs.
  const { data: enc } = await asUser.from("simulator_encounters")
    .select("id, case_id").eq("id", body.encounter_id).maybeSingle();
  if (!enc) return json({ error: "not your encounter" }, 403);

  // Read ground truth + rubric with the service role (no client read policy on truth).
  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data: caseRow } = await admin.from("simulator_cases")
    .select("truth, rubric").eq("id", enc.case_id).maybeSingle();
  if (!caseRow) return json({ error: "case not found" }, 404);

  const { intent, text } = resolve(body.tool, body.args ?? {}, caseRow.truth as Record<string, any>);
  const required: string[] = (caseRow.rubric as any)?.history?.required ?? [];
  const delta = intent === "current_state" ? 0 : (required.includes(intent) ? 2 : 1);

  await admin.from("simulator_encounter_events").insert({
    encounter_id: body.encounter_id,
    event_type: "TOOL",
    interpreted_intent: intent,
    tool_called: body.tool,
    tool_result: text,
    score_delta: delta,
  });

  // The model turns this fact into a natural in-character reply.
  return json({ result: text });
});
