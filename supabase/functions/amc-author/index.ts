// =============================================================================
// Curion — AMC Station Author (admin only). NEW and AMC-only: it uses its own
// prompt (no simulator case knowledge / prompts) and ONLY the Australian / AMC
// guideline library (amc_guidelines), never the simulator's guidelines.
//
// POST { action: "read_stem", note_path, task_types? } — reads the FIRST note photo
//   (the question page) and returns { scenario, discipline, main_focus, tasks, notes }
//   to pre-fill the builder (History 4 min, other tasks 2 min unless the page says).
//
// POST {
//   scenario: string,                   // the case as the admin typed it
//   discipline, main_focus,             // see _shared/amc/types.ts
//   tasks: [{ type, label, seconds, talks_to, who_answers, on_screen, image_url? }],   // exactly 480 s
//   note_paths?: string[],              // photos of the relevant notes, in bucket amc-notes (no limit)
//   guideline_ids?: string[],           // picked from amc_guidelines (a link, or a PDF in bucket amc-guidelines)
//   slug?: string
// }
// → { station }  — a draft in the amc_stations shape (is_published false). Never
//   writes to the database: the admin reviews, edits, test-plays and publishes.
//
// Multimodal Gemini (images + PDFs, no 40k-character cut). Large PDFs go through
// the Gemini Files API. Model: AMC_AUTHOR_MODEL (default gemini-3.8-flash), then
// AMC_AUTHOR_FALLBACK_MODEL (default gemini-2.5-flash) if that model fails.
// Images (X-ray / ECG / bloods) are ALWAYS the admin's own uploads — never generated.
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { serviceClient } from "../_shared/simulator/index.ts";
import { jsonResponse } from "../_shared/sim_guard.ts";
import { logEvent, errText } from "../_shared/log.ts";
import { AUTHOR_SYSTEM } from "../_shared/amc/prompts.ts";
import { readGuidelineLink } from "../_shared/amc/web.ts";
import { BUILT_IN_TASKS, DISCIPLINES, MAIN_FOCUS, taskTotalSeconds, type StationTask } from "../_shared/amc/types.ts";
import { STEM_SYSTEM, normaliseStem } from "../_shared/amc/stem.ts";

const json = (b: unknown, s = 200) => jsonResponse(b, s);
const GEMINI = "https://generativelanguage.googleapis.com";
const INLINE_LIMIT = 14 * 1024 * 1024;   // keep the inline request well under Gemini's 20 MB

type Part = { text: string } | { inline_data: { mime_type: string; data: string } } | { file_data: { mime_type: string; file_uri: string } };

function b64(bytes: Uint8Array): string {
  let bin = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) bin += String.fromCharCode(...bytes.subarray(i, i + chunk));
  return btoa(bin);
}

function mimeFor(path: string): string {
  const p = path.toLowerCase();
  if (p.endsWith(".pdf")) return "application/pdf";
  if (p.endsWith(".png")) return "image/png";
  if (p.endsWith(".webp")) return "image/webp";
  if (p.endsWith(".heic")) return "image/heic";
  return "image/jpeg";
}

/** Upload a large file through the Gemini Files API (resumable) and wait until it's ACTIVE. */
async function uploadToGemini(key: string, bytes: Uint8Array, mime: string, name: string): Promise<string> {
  const start = await fetch(`${GEMINI}/upload/v1beta/files?key=${key}`, {
    method: "POST",
    headers: {
      "X-Goog-Upload-Protocol": "resumable", "X-Goog-Upload-Command": "start",
      "X-Goog-Upload-Header-Content-Length": String(bytes.length), "X-Goog-Upload-Header-Content-Type": mime,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ file: { display_name: name.slice(0, 100) } }),
  });
  const url = start.headers.get("x-goog-upload-url");
  if (!start.ok || !url) throw new Error(`gemini upload start ${start.status}`);
  const up = await fetch(url, {
    method: "POST",
    headers: { "Content-Length": String(bytes.length), "X-Goog-Upload-Offset": "0", "X-Goog-Upload-Command": "upload, finalize" },
    body: new Blob([bytes as BlobPart]),
  });
  const file = (await up.json())?.file;
  if (!up.ok || !file?.uri) throw new Error(`gemini upload ${up.status}`);
  for (let i = 0; i < 30 && file.state && file.state !== "ACTIVE"; i++) {
    await new Promise((r) => setTimeout(r, 2000));
    const s = await (await fetch(`${GEMINI}/v1beta/${file.name}?key=${key}`)).json();
    file.state = s?.state;
    if (file.state === "FAILED") throw new Error("gemini file processing failed");
  }
  return file.uri as string;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await anon.auth.getUser(token);
  const uid = userData?.user?.id;
  if (!uid) return json({ error: "Please sign in." }, 401);
  const service = serviceClient();
  const { data: adminRow } = await service.from("admins").select("id").eq("id", uid).maybeSingle();
  if (!adminRow) return json({ error: "Admins only." }, 403);

  const key = Deno.env.get("GEMINI_API_KEY");
  if (!key) return json({ error: "Gemini isn't configured on the server." }, 503);

  let body: { scenario?: string; discipline?: string; main_focus?: string;
              tasks?: Partial<StationTask>[]; note_paths?: string[]; guideline_ids?: string[]; slug?: string;
              action?: string; note_path?: string; task_types?: { key: string; label: string }[] };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }

  // ---- Read the first note photo → pre-fill scenario, tasks and times ---------
  // { action: "read_stem", note_path, task_types? } → { scenario, discipline, main_focus, tasks, notes }
  if (body.action === "read_stem") {
    const path = String(body.note_path ?? "");
    if (!path) return json({ error: "Add the photos first." }, 400);
    const custom = (body.task_types ?? []).filter((c) => c && typeof c.key === "string")
      .map((c) => ({ key: String(c.key), label: String(c.label ?? c.key) })).slice(0, 30);
    const { data: img, error: dlErr } = await service.storage.from("amc-notes").download(path);
    if (dlErr || !img) return json({ error: "Couldn't open the first photo. Pick the photos again." }, 502);
    const parts: Part[] = [
      { text: "FIRST PAGE (the question page) of the admin's notes:" },
      { inline_data: { mime_type: mimeFor(path), data: b64(new Uint8Array(await img.arrayBuffer())) } },
    ];
    if (custom.length) parts.push({ text: `The admin's own task keys: ${JSON.stringify(custom)}` });
    let lastErr: unknown = null;
    for (const model of [Deno.env.get("AMC_AUTHOR_MODEL") ?? "gemini-3.8-flash",
                         Deno.env.get("AMC_AUTHOR_FALLBACK_MODEL") ?? "gemini-2.5-flash"]) {
      try {
        const res = await fetch(`${GEMINI}/v1beta/models/${model}:generateContent?key=${key}`, {
          method: "POST", signal: AbortSignal.timeout(60_000),
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            systemInstruction: { parts: [{ text: STEM_SYSTEM }] },
            contents: [{ role: "user", parts }],
            generationConfig: { temperature: 0.2, maxOutputTokens: 4096, responseMimeType: "application/json" },
          }),
        });
        const data = await res.json();
        if (!res.ok) throw new Error(`gemini ${res.status}: ${JSON.stringify(data).slice(0, 300)}`);
        const text = (data?.candidates?.[0]?.content?.parts ?? []).map((p: { text?: string }) => p.text ?? "").join("");
        const out = normaliseStem(JSON.parse(text.replace(/^```(?:json)?\s*|\s*```$/g, "")), custom);
        logEvent("info", "amc_author_stem_read", { user_id: uid, model, tasks: out.tasks.length });
        return json(out);
      } catch (e) {
        lastErr = e;
        logEvent("warn", "amc_author_stem_failed", { user_id: uid, model, msg: errText(e).slice(0, 300) });
      }
    }
    return json({ error: `Couldn't read the first photo: ${errText(lastErr).slice(0, 160)}` }, 502);
  }
  const scenario = (body.scenario ?? "").trim();
  if (!scenario) return json({ error: "Type the case scenario first." }, 400);
  if (!DISCIPLINES.includes(body.discipline as typeof DISCIPLINES[number])) return json({ error: "Pick a discipline." }, 400);
  if (!MAIN_FOCUS.includes(body.main_focus as typeof MAIN_FOCUS[number])) return json({ error: "Pick the main focus." }, 400);

  // The task timeline is the admin's, verbatim: exactly 8 minutes.
  const tasks: StationTask[] = (body.tasks ?? []).map((t, i) => {
    const b = BUILT_IN_TASKS[String(t.type)];
    return {
      key: `t${i + 1}`, type: String(t.type ?? "custom"), label: String(t.label ?? b?.label ?? "Task"),
      seconds: Math.round(Number(t.seconds) || 0), instruction: String(t.instruction ?? ""),
      talks_to: (t.talks_to ?? b?.talks_to ?? "examiner") as StationTask["talks_to"],
      who_answers: (t.who_answers ?? b?.who_answers ?? "nobody") as StationTask["who_answers"],
      on_screen: (t.on_screen ?? b?.on_screen ?? "examiner") as StationTask["on_screen"],
      ...(t.image_url ? { image_url: String(t.image_url) } : {}),
    };
  });
  if (!tasks.length) return json({ error: "Add at least one task." }, 400);
  if (tasks.some((t) => t.seconds < 60)) return json({ error: "Every task needs at least 1 minute." }, 400);
  if (taskTotalSeconds(tasks) !== 480) return json({ error: "The tasks must add up to exactly 8 minutes." }, 400);

  // ---- Sources: note photos (no limit) + picked AU guidelines (links or PDFs) --
  const parts: Part[] = [];
  const notePaths = [...new Set((body.note_paths ?? []).filter((p) => typeof p === "string" && p))];
  const guidelineIds = [...new Set((body.guideline_ids ?? []).filter((p) => typeof p === "string" && p))];
  const files: { bytes: Uint8Array; mime: string; label: string }[] = [];
  const pageTexts: { label: string; text: string }[] = [];
  try {
    // Downloads in parallel (a big stack of note photos shouldn't eat the time budget).
    const notes = await Promise.all(notePaths.map(async (p) => {
      const { data, error } = await service.storage.from("amc-notes").download(p);
      if (error || !data) throw new Error(`note ${p}: ${error?.message ?? "missing"}`);
      return { bytes: new Uint8Array(await data.arrayBuffer()), mime: mimeFor(p), label: `NOTES (the admin's own notes for this station): ${p.split("/").pop()}` };
    }));
    files.push(...notes);
    if (guidelineIds.length) {
      const { data: gl, error } = await service.from("amc_guidelines").select("id, title, storage_path, url").in("id", guidelineIds);
      if (error) throw new Error(error.message);
      await Promise.all((gl ?? []).map(async (g) => {
        const label = `AUSTRALIAN GUIDELINE: ${g.title}`;
        if (g.url) {
          const r = await readGuidelineLink(g.url);
          if (!r.ok) throw new Error(`guideline link "${g.title}" couldn't be read now — ${r.reason} Upload it as a PDF instead`);
          if (r.kind === "pdf") files.push({ bytes: r.bytes, mime: "application/pdf", label: `${label} (${r.finalUrl})` });
          else pageTexts.push({ label: `${label} (${r.finalUrl})`, text: r.text });
          return;
        }
        const { data, error: e2 } = await service.storage.from("amc-guidelines").download(g.storage_path);
        if (e2 || !data) throw new Error(`guideline ${g.title}: ${e2?.message ?? "missing"}`);
        files.push({ bytes: new Uint8Array(await data.arrayBuffer()), mime: mimeFor(g.storage_path), label });
      }));
    }
    // base64 grows files by 4/3; page text rides in the same request.
    const total = files.reduce((s, f) => s + f.bytes.length, 0) * 4 / 3
      + pageTexts.reduce((s, t) => s + t.text.length * 2, 0);
    const inline = total <= INLINE_LIMIT;
    // Past the inline limit everything goes through the Files API — uploaded in parallel.
    const uris = inline ? [] : await Promise.all(files.map((f) => uploadToGemini(key, f.bytes, f.mime, f.label)));
    files.forEach((f, i) => {
      parts.push({ text: f.label });
      parts.push(inline ? { inline_data: { mime_type: f.mime, data: b64(f.bytes) } }
                        : { file_data: { mime_type: f.mime, file_uri: uris[i] } });
    });
    for (const t of pageTexts) parts.push({ text: `${t.label}\n--- guideline web page (simplified HTML; tables kept) ---\n${t.text}\n--- end of page ---` });
  } catch (e) {
    logEvent("error", "amc_author_sources_failed", { user_id: uid, msg: errText(e) });
    return json({ error: `Couldn't read the notes / guidelines: ${errText(e).slice(0, 200)}` }, 502);
  }

  const taskList = tasks.map((t, i) => ({
    index: i + 1, task: t.label, type: t.type, minutes: t.seconds / 60,
    candidate_talks_to: t.talks_to, who_answers: t.who_answers,
    supplied_image: t.on_screen === "image" ? (t.image_url ? "yes — the admin uploaded the real image" : "the admin will upload the real image") : "no",
  }));
  parts.push({ text: `DISCIPLINE: ${body.discipline}\nPREDOMINANT ASSESSMENT AREA (main focus): ${body.main_focus}\n\nFIXED TASKS (exactly 8 minutes — keep them exactly):\n${JSON.stringify(taskList, null, 2)}\n\nCASE SCENARIO (typed by the admin):\n${scenario}` });

  const models = [Deno.env.get("AMC_AUTHOR_MODEL") ?? "gemini-3.8-flash",
                  Deno.env.get("AMC_AUTHOR_FALLBACK_MODEL") ?? "gemini-2.5-flash"];
  let model = models[0];
  let station: Record<string, unknown> | null = null;
  let lastErr: unknown = null;
  for (const m of models) {
  model = m;
  try {
    const res = await fetch(`${GEMINI}/v1beta/models/${model}:generateContent?key=${key}`, {
      method: "POST",
      signal: AbortSignal.timeout(140_000),
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        systemInstruction: { parts: [{ text: AUTHOR_SYSTEM }] },
        contents: [{ role: "user", parts }],
        generationConfig: { temperature: 0.4, maxOutputTokens: 32768, responseMimeType: "application/json" },
      }),
    });
    const data = await res.json();
    if (!res.ok) throw new Error(`gemini ${res.status}: ${JSON.stringify(data).slice(0, 300)}`);
    const text = (data?.candidates?.[0]?.content?.parts ?? []).map((p: { text?: string }) => p.text ?? "").join("");
    station = JSON.parse(text.replace(/^```(?:json)?\s*|\s*```$/g, ""));
    break;
  } catch (e) {
    lastErr = e;
    logEvent("warn", "amc_author_model_failed", { user_id: uid, model, msg: errText(e).slice(0, 300) });
  }
  }
  if (!station) {
    logEvent("error", "amc_author_failed", { user_id: uid, msg: errText(lastErr) });
    return json({ error: `Generation failed: ${errText(lastErr).slice(0, 200)}` }, 502);
  }

  // ---- Normalise into the amc_stations shape (the admin's tasks win) ---------
  const instr = Array.isArray(station.task_instructions) ? station.task_instructions as string[] : [];
  const finalTasks = tasks.map((t, i) => ({ ...t, instruction: t.instruction || String(instr[i] ?? t.label) }));
  const examiner = (station.examiner ?? {}) as Record<string, unknown>;
  let title = String(station.title ?? "A patient in the clinic");
  const dx = String(examiner.diagnosis ?? "").toLowerCase();
  if (dx && dx.length > 3 && title.toLowerCase().includes(dx)) title = "A patient in the clinic";
  const slug = (body.slug || String(station.slug ?? "") || `AMC_${Date.now()}`).toUpperCase().replace(/[^A-Z0-9_]+/g, "_").slice(0, 60);

  return json({
    station: {
      slug, title, discipline: body.discipline, main_focus: body.main_focus, reading_seconds: 120,
      tasks: finalTasks,
      candidate: station.candidate ?? {},
      patient: station.patient ?? {},
      examiner,
      marking: station.marking ?? {},
      sources: { scenario, note_paths: notePaths, guideline_ids: guidelineIds, model },
      is_published: false,
    },
  });
});
