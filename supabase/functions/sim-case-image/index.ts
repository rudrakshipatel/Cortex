// =============================================================================
// Curion — Simulator result pictures (admin only)
//
// Makes the picture for one investigation of a simulator case from its written
// description. Curion Admin calls it once per picture, stores the result, and
// every player then sees the same stored picture (no per-player generation).
//
// POST { type, name, description, age?, sex? }
//   type "ecg"      → { ecg }                  measurements; Curion Admin draws the trace
//   any other type  → { image_base64, mime }   painted by the image model
// Never writes to the database or storage.
//
// Env: SIM_CASE_IMAGE_MODEL (default SIM_MODEL_IMAGE, then gpt-image-2.6-flare),
//      SIM_CASE_IMAGE_QUALITY (default "high"), SIM_ECG_MODEL (default gemini-3.8-flash).
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { ECG_SYSTEM, isImageType, normaliseEcg12, scanPrompt } from "../_shared/simulator/result_image.ts";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

async function readEcg(description: string) {
  const key = Deno.env.get("GEMINI_API_KEY");
  if (!key) throw new Error("Gemini isn't configured on the server.");
  let last: unknown;
  for (const model of [Deno.env.get("SIM_ECG_MODEL") ?? "gemini-3.8-flash", "gemini-2.5-flash"]) {
    try {
      const res = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`, {
        method: "POST", signal: AbortSignal.timeout(45_000),
        headers: { "Content-Type": "application/json", "x-goog-api-key": key },
        body: JSON.stringify({
          systemInstruction: { parts: [{ text: ECG_SYSTEM }] },
          contents: [{ role: "user", parts: [{ text: `ECG DESCRIPTION:\n${description}` }] }],
          generationConfig: { temperature: 0, maxOutputTokens: 8192, responseMimeType: "application/json" },
        }),
      });
      if (!res.ok) throw new Error(`gemini ${res.status}: ${(await res.text()).slice(0, 200)}`);
      const data = await res.json();
      const text = (data?.candidates?.[0]?.content?.parts ?? []).map((p: { text?: string }) => p.text ?? "").join("");
      return normaliseEcg12(JSON.parse(text.replace(/^```(?:json)?\s*|\s*```$/g, "")));
    } catch (e) { last = e; console.error("sim-case-image ecg", model, String(e).slice(0, 300)); }
  }
  throw last;
}

async function paint(prompt: string): Promise<string> {
  const key = Deno.env.get("OPENAI_API_KEY");
  if (!key) throw new Error("The image model isn't configured on the server.");
  const model = Deno.env.get("SIM_CASE_IMAGE_MODEL") ?? Deno.env.get("SIM_MODEL_IMAGE") ?? "gpt-image-2.6-flare";
  const res = await fetch("https://api.openai.com/v1/images/generations", {
    method: "POST", signal: AbortSignal.timeout(130_000),
    headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
    body: JSON.stringify({ model, prompt, size: "1024x1024", quality: Deno.env.get("SIM_CASE_IMAGE_QUALITY") ?? "high", n: 1 }),
  });
  if (!res.ok) throw new Error(`image model ${res.status}: ${(await res.text()).slice(0, 300)}`);
  const b64 = (await res.json())?.data?.[0]?.b64_json;
  if (!b64) throw new Error("the image model returned no image");
  return b64;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!);
  const uid = token ? (await anon.auth.getUser(token)).data?.user?.id : undefined;
  if (!uid) return json({ error: "Please sign in." }, 401);
  const service = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data: admin } = await service.from("admins").select("id").eq("id", uid).maybeSingle();
  if (!admin) return json({ error: "Admins only." }, 403);

  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  const type = body.type;
  const name = typeof body.name === "string" ? body.name.trim() : "";
  const description = typeof body.description === "string" ? body.description.trim() : "";
  if (!isImageType(type)) return json({ error: "Unknown picture type." }, 400);
  if (!name || !description) return json({ error: "The picture needs an investigation and a description." }, 400);

  try {
    if (type === "ecg") return json({ ecg: await readEcg(description.slice(0, 6000)) });
    const prompt = scanPrompt({
      type, name, description,
      age: typeof body.age === "number" ? body.age : undefined,
      sex: typeof body.sex === "string" ? body.sex : undefined,
    });
    return json({ image_base64: await paint(prompt), mime: "image/png" });
  } catch (e) {
    console.error("sim-case-image", type, String(e).slice(0, 400));
    return json({ error: type === "ecg" ? "Couldn't read this ECG description. Try again." : "Couldn't make this picture. Try again." }, 502);
  }
});
