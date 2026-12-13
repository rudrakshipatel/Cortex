// =============================================================================
// Cortex — Simulator case title generator (admin)
//
// Produces a short, intriguing PRESENTATION title for a simulated case from the
// patient's story — and NEVER the diagnosis. Used by the admin app's save-time
// guard: when a pasted/imported case title looks like the diagnosis, the title is
// regenerated here so players never see the answer on the case card. The LLM key
// stays server-side; the diagnosis is sent only so the title can avoid its words.
//
// Body: { complaint, age?, sex?, diagnosis? }   Returns: { title }
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { buildRouter } from "../_shared/simulator/index.ts";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await anon.auth.getUser(token);
  if (!userData?.user) return json({ error: "Please sign in." }, 401);
  // Only the Admin app names cases. Without this, any player had a free LLM endpoint.
  const { data: adminRow } = await anon.from("admins").select("id").eq("id", userData.user.id).maybeSingle();
  if (!adminRow) return json({ error: "Admins only." }, 403);

  let body: { complaint?: string; age?: unknown; sex?: string; diagnosis?: string };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  const complaint = String(body.complaint ?? "").slice(0, 600);
  const sex = String(body.sex ?? "");
  const age = body.age ?? "?";
  const diagnosis = String(body.diagnosis ?? "").slice(0, 300);

  const system = [
    "You name a simulated clinical case for a medical-education app.",
    "Give a SHORT, intriguing PRESENTATION title (2–6 words) based ONLY on the patient's story and the symptoms the learner first sees.",
    "NEVER mention, name, or hint at the diagnosis or ANY disease/condition/organism name, and never use a word from the given diagnosis.",
    "Good examples: \"Thirsty and Breathless\", \"The Sunken Eyes\", \"Chest Pain in the Morning\", \"Sudden Left-Sided Weakness\", \"A Racing, Fluttering Chest\".",
    "Return ONLY JSON: {\"title\": string}.",
  ].join("\n");
  const user = `Patient: ${age}y ${sex}.\nPresenting complaint: ${complaint}\nDiagnosis to AVOID naming or echoing in the title: ${diagnosis}`;

  try {
    const router = buildRouter(Deno.env.get);
    const res = await router.run("nlu", {
      system, messages: [{ role: "user", content: user }], json: true, temperature: 0.7,
    });
    const o = (res.json ?? {}) as Record<string, unknown>;
    let title = typeof o.title === "string" ? o.title.trim() : "";
    title = title.replace(/^["']|["']$/g, "").trim().slice(0, 80);
    if (!title) return json({ error: "no title produced" }, 502);
    return json({ title });
  } catch (e) {
    console.error("simulator-title", String(e));
    return json({ error: "Couldn't generate a title right now." }, 502);
  }
});
