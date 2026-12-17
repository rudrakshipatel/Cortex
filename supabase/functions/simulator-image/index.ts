// =============================================================================
// Cortex — Simulator imaging illustration
//
// Generates a small, ILLUSTRATIVE image for an imaging result (X-ray / CT / MRI /
// ultrasound / ECG) so the Chart's Imaging tab has a picture, not just text.
// Cost-controlled: short prompt, low quality, small size, and the client caches
// per result so each image is generated at most once. NOT diagnostically
// accurate — purely a visual aid, labelled as such in the UI.
//
// Body: { name: string, result: string, prompt?: string, case_id?: string, encounter_id?: string }
// Returns: { image_base64, mime }. Costs AI credits (free on a non-Pro user's free case).
// When `prompt` is given (the Investigation Result Engine's structured
// imageGenerationPrompt) it is used verbatim; otherwise a short generic prompt is
// built from name + result.
// Model/provider are env-overridable: SIM_IMAGE_PROVIDER (default "openai"),
// SIM_MODEL_IMAGE (default "gpt-image-2.6-flare"; gpt-image-1 was shut down 23 Oct 2026).
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { creditGate, chargeCredits, insufficientCredits } from "../_shared/credits.ts";
import { hasRecentEncounter, dailyCap } from "../_shared/limits.ts";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

/** A deliberately SHORT prompt — keeps cost/latency down. */
function imagePrompt(name: string, result: string): string {
  const n = name.trim().slice(0, 60);
  const r = result.replace(/\s+/g, " ").trim().slice(0, 120);
  return `Illustrative medical ${n}, realistic grayscale radiology style. Findings: ${r}`;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok");
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await anon.auth.getUser(token);
  if (!userData?.user) return json({ error: "Please sign in." }, 401);

  let body: { name?: string; result?: string; prompt?: string; case_id?: string; encounter_id?: string };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  const name = (body.name ?? "").trim();
  const result = (body.result ?? "").trim();
  const customPrompt = (body.prompt ?? "").trim();
  if (!name && !customPrompt) return json({ error: "missing name" }, 400);

  const service = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const gate = await creditGate(service, userData.user.id, body.case_id || null);
  if (!gate.allowed) return insufficientCredits();
  // Images only exist inside a simulator case: refuse callers who aren't playing one.
  if (!(await hasRecentEncounter(service, userData.user.id))) return json({ error: "Start a simulator case first." }, 403);
  const capped = await dailyCap(service, userData.user.id, "simulator-image");
  if (capped) return capped;

  const provider = Deno.env.get("SIM_IMAGE_PROVIDER") ?? "openai";
  const model = Deno.env.get("SIM_MODEL_IMAGE") ?? "gpt-image-2.6-flare";
  // Prefer the engine's structured prompt (clamped); fall back to the generic one.
  const prompt = customPrompt ? customPrompt.slice(0, 900) : imagePrompt(name, result);

  try {
    if (provider === "openai") {
      const key = Deno.env.get("OPENAI_API_KEY");
      if (!key) return json({ error: "image model not configured" }, 500);
      const ctrl = new AbortController();
      const timer = setTimeout(() => ctrl.abort(), 45_000);
      let res: Response;
      try {
        res = await fetch("https://api.openai.com/v1/images/generations", {
          method: "POST",
          signal: ctrl.signal,
          headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
          body: JSON.stringify({ model, prompt, size: "1024x1024", quality: "low", n: 1 }),
        });
      } finally { clearTimeout(timer); }
      if (!res.ok) {
        console.error("simulator-image provider", res.status, (await res.text()).slice(0, 300));
        return json({ error: "Image generation is unavailable right now." }, 502);
      }
      const data = await res.json();
      const b64 = data?.data?.[0]?.b64_json;
      if (!b64) return json({ error: "no image returned" }, 502);
      if (gate.charge) await chargeCredits(service, userData.user.id, "image",
        { extra: [{ kind: "image", model, images: 1 }] }, body.encounter_id ?? null);
      return json({ image_base64: b64, mime: "image/png" });
    }
    return json({ error: `unknown image provider "${provider}"` }, 500);
  } catch (e) {
    console.error("simulator-image", String(e));
    return json({ error: "Image generation is unavailable right now." }, 502);
  }
});
