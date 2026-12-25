// =============================================================================
// Curion — Simulator result pictures (admin only)
//
// Makes the picture for one investigation of a simulator case from its written
// description. Curion Admin calls it once per picture, stores the result, and
// every player then sees the same stored picture (no per-player generation).
//
// POST { type, name, description, age?, age_months?, sex?, film? }
//   → { image_base64, mime, film? }, painted by the image model. Scans only, never an ECG.
// film: true asks for a moving scan (CT, MRI, echo…): one sheet of nine frames, 3 × 3, that
// the apps play as a short loop. A text model first plans the nine frames. The answer's `film` says how it moves; none = a still.
// Never writes to the database or storage.
//
// Env: SIM_CASE_IMAGE_MODEL (default SIM_MODEL_IMAGE, then gpt-image-2.6-flare),
//      SIM_CASE_IMAGE_QUALITY (default "high"), SIM_FILM_PLAN_MODEL (default gemini-3.8-flash).
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import {
  FILM_SHEET, type FilmMotion, filmMotion, type FilmPlan, filmPlanRequest, filmPlanSystem, filmPrompt, isImageType, normaliseFilmPlan, scanPrompt,
} from "../_shared/simulator/result_image.ts";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

/** What belongs in each frame. Two tries, so that with the painting it stays inside the 150 s limit. */
async function planFilm(scan: Parameters<typeof filmPlanRequest>[0], motion: FilmMotion): Promise<FilmPlan> {
  const key = Deno.env.get("GEMINI_API_KEY");
  if (!key) throw new Error("Gemini isn't configured on the server.");
  let last: unknown;
  const tries: [string, number][] = [[Deno.env.get("SIM_FILM_PLAN_MODEL") ?? "gemini-3.8-flash", 35_000], ["gemini-2.5-flash", 25_000]];
  for (const [model, ms] of tries) {
    try {
      const res = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`, {
        method: "POST", signal: AbortSignal.timeout(ms),
        headers: { "Content-Type": "application/json", "x-goog-api-key": key },
        body: JSON.stringify({
          systemInstruction: { parts: [{ text: filmPlanSystem(motion) }] },
          contents: [{ role: "user", parts: [{ text: filmPlanRequest(scan) }] }],
          generationConfig: { temperature: 0.2, maxOutputTokens: 16384, responseMimeType: "application/json" },
        }),
      });
      if (!res.ok) throw new Error(`gemini ${res.status}: ${(await res.text()).slice(0, 200)}`);
      const data = await res.json();
      const text = (data?.candidates?.[0]?.content?.parts ?? []).map((p: { text?: string }) => p.text ?? "").join("");
      const plan = normaliseFilmPlan(JSON.parse(text.replace(/^```(?:json)?\s*|\s*```$/g, "")));
      console.log("sim-case-image plan", model, JSON.stringify(plan));
      return plan;
    } catch (e) { last = e; console.error("sim-case-image plan", model, String(e).slice(0, 300)); }
  }
  throw last;
}

async function paint(prompt: string, side: number, ms = 130_000): Promise<string> {
  const key = Deno.env.get("OPENAI_API_KEY");
  if (!key) throw new Error("The image model isn't configured on the server.");
  const model = Deno.env.get("SIM_CASE_IMAGE_MODEL") ?? Deno.env.get("SIM_MODEL_IMAGE") ?? "gpt-image-2.6-flare";
  const res = await fetch("https://api.openai.com/v1/images/generations", {
    method: "POST", signal: AbortSignal.timeout(ms),
    headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
    body: JSON.stringify({ model, prompt, size: `${side}x${side}`, quality: Deno.env.get("SIM_CASE_IMAGE_QUALITY") ?? "high", n: 1 }),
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
    const scan = {
      type, name, description,
      age: typeof body.age === "number" ? body.age : undefined,
      ageMonths: typeof body.age_months === "number" ? body.age_months : undefined,
      sex: typeof body.sex === "string" ? body.sex : undefined,
    };
    const film = body.film === true ? filmMotion(type, name) : null;
    if (film) {
      const plan = await planFilm(scan, film);
      return json({ image_base64: await paint(filmPrompt(scan, film, plan), FILM_SHEET, 80_000), mime: "image/png", film });
    }
    return json({ image_base64: await paint(scanPrompt(scan), 1024), mime: "image/png" });
  } catch (e) {
    console.error("sim-case-image", type, String(e).slice(0, 400));
    return json({ error: "Couldn't make this picture. Try again." }, 502);
  }
});
