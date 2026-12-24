// =============================================================================
// Curion — Make Your Own Cases (player-facing; Pro only; credits at real cost)
//
// POST (player JWT) {
//   mode?: "auto" (default — topic is the player's own description, ≤ 400 chars) | "symptom" | "diagnosis",
//   topic: string,
//   difficulty: "medical_student" | "intern" | "resident" | "random",
//   language: "english", minutes: 6–20,
//   pdf_path?: "<uid>/<id>.pdf" (bucket user-case-pdfs, ≤ 20 pages, ≤ 15 MB), pdf_name?: string,
//   confirmed?: true   // the player accepted "Did you mean …?"
// }
//   → 200 { suggestion }                       small typo: ask the player first (nothing charged)
//   → 422 { error: "not_enough_info" | "pdf_too_long" | … , message }   (nothing charged)
//   → 403 { error: "pro_required" }   402 insufficient_credits   409 already_generating
//   → 202 { job_id }                            writing started; poll get_my_user_cases()
//
// Sources: with a PDF, ONLY the PDF. Without one, ONLY Curion's library
// (studio.curion.health: the indexed Harrison volumes + the library's indexed
// guidelines, through the Studio's doc-processor). The web is never searched.
//
// The free Supabase plan stops a call after 150 s, so the writing runs as short
// steps (prepare → write → [fix] → review → [repair] → save), each its own call to
// this function (service-role bearer), with the state in user_cases.work. A
// generation that stops is shown as failed after 15 minutes. Credits are charged
// ONCE, only when the case is saved; a failed generation costs nothing. The
// uploaded PDF is deleted when the generation ends, whatever the outcome.
//
// Deploy with --no-verify-jwt: this function checks the player's JWT itself and
// accepts its own step calls only with the exact service-role key.
// =============================================================================

import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";
import { PDFDocument } from "https://esm.sh/pdf-lib@1.17.1";
import { serviceClient } from "../_shared/simulator/index.ts";
import { jsonResponse } from "../_shared/sim_guard.ts";
import { logEvent, errText } from "../_shared/log.ts";
import { chargeCredits, insufficientCredits, type ExtraSpend } from "../_shared/credits.ts";
import {
  applyCorrections, ensureDiagnosisInMenu, ERRORS, evidenceIsSufficient, evidenceText, fallbackTitle,
  LEVEL_BRIEF, LEVEL_LABEL, MAX_PDF_BYTES, MAX_PDF_PAGES, normalizeCase, parseInput, pickDifferential,
  resolveLevel, sourceList, titleLeaksDiagnosis, validateCase,
  type EvidenceResult, type GenerateInput, type Level,
} from "../_shared/user_case/logic.ts";
import {
  CASE_SYSTEM, casePrompt, differentialsPrompt, PDF_REVIEW_SYSTEM, REPAIR_SYSTEM, TOPIC_CHECK_SYSTEM,
} from "../_shared/user_case/prompts.ts";
import { deleteGeminiFile, geminiJSON, models, pdfPart, type Part } from "../_shared/user_case/gemini.ts";
import { processorConfigured, retrieveEvidence, reviewCase } from "../_shared/user_case/processor.ts";
import { pushToUser } from "../_shared/user_case/push.ts";
import { withCast } from "../_shared/simulator/cast.ts";

declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void } | undefined;

const json = (b: unknown, s = 200) => jsonResponse(b, s);
const BUCKET = "user-case-pdfs";
type Step = "prepare" | "write" | "fix" | "review" | "repair";

interface Work {
  step?: Step;
  level?: Level;
  specialty?: string;
  candidates?: string[];
  ci?: number;                     // which candidate diagnosis we're on
  diagnosis?: string;
  evidence?: EvidenceResult;       // library passages (no PDF)
  geminiFile?: string;             // Files API name of a large PDF (reused between steps)
  draft?: Record<string, unknown>;
  problems?: string[];
  critical?: string[];
  sourceNotes?: string;
  spend?: ExtraSpend[];
  charge?: boolean;
  retried?: Step[];                // steps already given their one second try
}
interface Job {
  id: string; user_id: string; status: string; mode: "symptom" | "diagnosis"; topic: string; brief: string | null;
  difficulty_choice: string; minutes: number; source: "library" | "pdf"; pdf_name: string | null;
  work: Work;
}

function background(p: Promise<unknown>) {
  if (typeof EdgeRuntime !== "undefined" && EdgeRuntime?.waitUntil) EdgeRuntime.waitUntil(p);
  else p.catch(() => {});
}

// ---- Entry ---------------------------------------------------------------------
Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok");
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  let body: Record<string, unknown>;
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }

  // A step call from this function itself.
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  if (body.action === "continue") {
    if (!serviceKey || !timingSafeEqual(token, serviceKey)) return json({ error: "forbidden" }, 403);
    const jobId = String(body.job_id ?? ""), step = String(body.step ?? "") as Step;
    background(runStep(jobId, step));
    return json({ ok: true }, 202);
  }
  return await start(req, token, body);
});

function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

// ---- 1. The player's request: checks, then the first step ------------------------
async function start(_req: Request, token: string, body: Record<string, unknown>): Promise<Response> {
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await anon.auth.getUser(token);
  const uid = userData?.user?.id;
  if (!uid) return json({ error: "Please sign in." }, 401);
  const service = serviceClient();

  const parsed = parseInput(body, uid);
  if ("error" in parsed) return json({ error: "bad_request", message: parsed.error }, 400);
  const input = parsed.input;
  const dropPdf = () => input.pdfPath ? service.storage.from(BUCKET).remove([input.pdfPath]).then(() => {}, () => {}) : Promise.resolve();

  // Pro only; with credits on, more than 10 credits (like starting a case).
  const { data: gate, error: gateErr } = await service.rpc("user_case_gate", { p_user: uid });
  if (gateErr || !gate) { logEvent("error", "user_case_gate_failed", { user_id: uid, msg: gateErr?.message }); return json({ error: "Please try again in a moment." }, 503); }
  if (gate.pro_required) { await dropPdf(); return json({ error: "pro_required" }, 403); }
  if (!gate.allowed) { await dropPdf(); return insufficientCredits(); }

  const key = Deno.env.get("GEMINI_API_KEY");
  if (!key) return json({ error: "generation_failed", message: ERRORS.generation_failed }, 503);

  // One case at a time per player (no daily limit).
  const since = new Date(Date.now() - 15 * 60_000).toISOString();
  const { data: busy } = await service.from("user_cases").select("id")
    .eq("user_id", uid).eq("status", "generating").gt("updated_at", since).limit(1);
  if (busy?.length) { await dropPdf(); return json({ error: "already_generating", job_id: busy[0].id, message: "Dr. Vix is still writing your last case." }, 409); }

  const spend: ExtraSpend[] = [];
  // Spelling check: small typo → ask; unreadable → not enough information. Free.
  let topic = input.topic;
  let mode: "symptom" | "diagnosis" = input.mode === "auto" ? "symptom" : input.mode;
  let specialty: string | undefined;
  try {
    const { json: check } = await geminiJSON(key, {
      system: TOPIC_CHECK_SYSTEM, temperature: 0, maxTokens: 1024, timeoutMs: 25_000,
      parts: [{ text: input.mode === "auto"
        ? `The player described the case they want.\nThey typed: "${input.topic}"`
        : `The player chose to build the case from a ${input.mode.toUpperCase()}.\nThey typed: "${input.topic}"` }],
    }, spend);
    const verdict = String(check.verdict ?? "ok");
    const corrected = String(check.corrected ?? "").trim();
    specialty = typeof check.specialty === "string" ? check.specialty : undefined;
    if (verdict === "unclear" && !input.confirmed) {
      await dropPdf();
      return json({ error: "not_enough_info", message: ERRORS.not_enough_info }, 422);
    }
    if (verdict === "typo" && corrected && !input.confirmed) {
      return json({ suggestion: corrected });     // the PDF stays uploaded for the retry
    }
    if (input.mode === "auto") {
      // Their own words: a named diagnosis is played as that diagnosis; anything else is a
      // presentation, and Dr. Vix picks a hidden diagnosis that fits it.
      const dx = String(check.diagnosis ?? "").trim();
      const label = String(check.label ?? "").trim();
      if (check.kind === "diagnosis" && dx) { mode = "diagnosis"; topic = dx.slice(0, 80); }
      else if (verdict === "typo" && corrected) topic = corrected.slice(0, 80);
      else if (label) topic = label.slice(0, 80);
    } else if (corrected && verdict === "ok") topic = corrected.slice(0, 80);
  } catch (e) {
    logEvent("warn", "user_case_check_failed", { user_id: uid, msg: errText(e).slice(0, 200) });  // go on with what they typed
  }

  // PDF: ≤ 15 MB, ≤ 20 pages (checked again here — the app checks first).
  if (input.pdfPath) {
    const problem = await checkPdf(service, input.pdfPath);
    if (problem) { await dropPdf(); return json({ error: problem, message: ERRORS[problem] }, 422); }
  } else if (!processorConfigured()) {
    return json({ error: "library_unavailable", message: ERRORS.library_unavailable }, 503);
  }

  // Keep the player's own description when it says more than the short label.
  const brief = input.mode === "auto" && input.topic.toLowerCase() !== topic.toLowerCase() ? input.topic.slice(0, 400) : null;
  if (input.mode === "auto" && !brief) topic = input.topic.slice(0, 80);
  if (topic.length < 2) topic = input.topic.slice(0, 80);
  const work: Work = { step: "prepare", specialty, spend, charge: gate.charge !== false };
  const { data: job, error: insErr } = await service.from("user_cases").insert({
    user_id: uid, status: "generating", stage: input.pdfPath ? "reading" : "searching",
    mode, topic, brief, difficulty_choice: input.difficulty, language: input.language,
    minutes: input.minutes, source: input.pdfPath ? "pdf" : "library", pdf_name: input.pdfName,
    work: { ...work, pdfPath: input.pdfPath },
  }).select("id").single();
  if (insErr || !job) {
    logEvent("error", "user_case_insert_failed", { user_id: uid, msg: insErr?.message });
    await dropPdf();
    return json({ error: "generation_failed", message: ERRORS.generation_failed }, 500);
  }
  logEvent("info", "user_case_started", { user_id: uid, job_id: job.id, mode, source: input.pdfPath ? "pdf" : "library", minutes: input.minutes, difficulty: input.difficulty });
  background(runStep(job.id, "prepare"));
  return json({ job_id: job.id, topic }, 202);
}

async function checkPdf(service: SupabaseClient, path: string): Promise<string | null> {
  const { data, error } = await service.storage.from(BUCKET).download(path);
  if (error || !data) return "pdf_unreadable";
  const bytes = new Uint8Array(await data.arrayBuffer());
  if (bytes.length > MAX_PDF_BYTES) return "pdf_too_big";
  if (!(bytes[0] === 0x25 && bytes[1] === 0x50 && bytes[2] === 0x44 && bytes[3] === 0x46)) return "pdf_unreadable";  // %PDF
  try {
    const doc = await PDFDocument.load(bytes, { ignoreEncryption: true, updateMetadata: false });
    if (doc.getPageCount() > MAX_PDF_PAGES) return "pdf_too_long";
    if (doc.getPageCount() < 1) return "pdf_unreadable";
  } catch {
    return "pdf_unreadable";
  }
  return null;
}

// ---- 2. Steps --------------------------------------------------------------------
const STAGE: Record<Step, string> = {
  prepare: "searching", write: "writing", fix: "findings", review: "safety", repair: "safety",
};

async function runStep(jobId: string, step: Step): Promise<void> {
  const service = serviceClient();
  const { data: row } = await service.from("user_cases").select("*").eq("id", jobId).maybeSingle();
  const job = row as (Job & { work: Work & { pdfPath?: string } }) | null;
  if (!job || job.status !== "generating" || job.work?.step !== step) return;   // deleted, finished, or a duplicate call
  const work = job.work;
  work.spend ??= [];
  const key = Deno.env.get("GEMINI_API_KEY") ?? "";
  try {
    const pdf = work.pdfPath ? await loadPdfPart(service, key, work) : null;
    switch (step) {
      case "prepare": return await prepare(service, key, job, work, pdf);
      case "write":   return await write(service, key, job, work, pdf);
      case "fix":     return await fix(service, key, job, work, pdf);
      case "review":  return await review(service, key, job, work, pdf);
      case "repair":  return await repair(service, key, job, work, pdf);
    }
  } catch (e) {
    logEvent("error", "user_case_step_failed", { job_id: jobId, user_id: job.user_id, step, msg: errText(e).slice(0, 400) });
    // A slow or busy AI service gets one second try, in a fresh call.
    if (!work.retried?.includes(step)) {
      work.retried = [...(work.retried ?? []), step];
      try { return await next(service, job, work, step, STAGE[step]); } catch { /* give up below */ }
    }
    await fail(service, job, work, step === "prepare" && job.source === "library" ? "library_unavailable" : "generation_failed");
  }
}

async function loadPdfPart(service: SupabaseClient, key: string, work: Work & { pdfPath?: string }): Promise<Part> {
  if (work.geminiFile) return { file_data: { mime_type: "application/pdf", file_uri: work.geminiFile } };
  const { data, error } = await service.storage.from(BUCKET).download(work.pdfPath!);
  if (error || !data) throw new Error(`pdf download: ${error?.message ?? "missing"}`);
  const { part, fileName } = await pdfPart(key, new Uint8Array(await data.arrayBuffer()), "guideline.pdf");
  if (fileName && "file_data" in part) {
    work.geminiFile = part.file_data.file_uri;
    (work as Record<string, unknown>).geminiFileName = fileName;
  }
  return part;
}

async function save(service: SupabaseClient, job: Job, patch: Record<string, unknown>, work: Work) {
  await service.from("user_cases").update({ ...patch, work, updated_at: new Date().toISOString() }).eq("id", job.id);
}

/** Save the state and hand over to the next step (a new call, so each stays under 150 s). */
async function next(service: SupabaseClient, job: Job, work: Work, step: Step, stage: string) {
  work.step = step;
  await save(service, job, { stage }, work);
  const url = `${Deno.env.get("SUPABASE_URL")}/functions/v1/user-case`;
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  for (let attempt = 0; attempt < 3; attempt++) {
    try {
      const r = await fetch(url, {
        method: "POST", signal: AbortSignal.timeout(20_000),
        headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
        body: JSON.stringify({ action: "continue", job_id: job.id, step }),
      });
      await r.body?.cancel();
      if (r.ok) return;
    } catch { /* retry */ }
    await new Promise((r) => setTimeout(r, 800 * (attempt + 1)));
  }
  throw new Error(`couldn't start step ${step}`);
}

async function prepare(service: SupabaseClient, key: string, job: Job, work: Work, pdf: Part | null) {
  work.level ??= resolveLevel(job.difficulty_choice as GenerateInput["difficulty"]);
  if (!work.candidates) {
    if (job.mode === "diagnosis") {
      work.candidates = [job.topic];
    } else {
      await save(service, job, { stage: "choosing" }, work);
      const { json: d } = await geminiJSON(key, {
        system: "You are a senior clinician-educator. Return only JSON.", temperature: 0.9, maxTokens: 2048, timeoutMs: 45_000,
        parts: [...(pdf ? [pdf] : []), { text: differentialsPrompt(job.topic, LEVEL_BRIEF[work.level], !!pdf, job.brief ?? undefined) }],
      }, work.spend!);
      const options = Array.isArray(d.diagnoses) ? d.diagnoses.map(String) : [];
      if (!options.length) return await fail(service, job, work, pdf ? "pdf_not_covering" : "not_enough_info");
      const { data: recent } = await service.from("user_cases").select("diagnosis")
        .eq("user_id", job.user_id).eq("mode", "symptom").eq("topic", job.topic).not("diagnosis", "is", null)
        .order("created_at", { ascending: false }).limit(8);
      work.candidates = pickDifferential(options, (recent ?? []).map((r) => String(r.diagnosis))).slice(0, 3);
    }
    work.ci = 0;
    // The library search can take over a minute: give it a call of its own.
    if (!pdf && job.mode === "symptom") return await next(service, job, work, "prepare", "searching");
  }
  const candidate = work.candidates[work.ci ?? 0];
  if (pdf) {   // the PDF is the only source: the writer decides whether it covers the diagnosis
    work.diagnosis = candidate;
    return await next(service, job, work, "write", "writing");
  }
  // Curion's library: Harrison + the library's indexed guidelines (never the web).
  await save(service, job, { stage: "searching" }, work);
  const { data: lib } = await service.rpc("user_case_library");
  const storeName = lib?.store_name as string | undefined;
  const harrisonIds = (lib?.harrison_ids ?? []) as string[];
  if (!storeName) return await fail(service, job, work, "library_unavailable");
  const ev = await retrieveEvidence({ storeName, topic: candidate, harrisonIds });
  if (ev.usage?.input_tokens || ev.usage?.output_tokens) {
    work.spend!.push({ kind: "tokens", model: ev.model || "gemini-3.5-flash-lite",
                       inputTokens: ev.usage.input_tokens ?? 0, outputTokens: ev.usage.output_tokens ?? 0 });
  }
  if (!evidenceIsSufficient(ev)) {
    work.ci = (work.ci ?? 0) + 1;
    if (work.ci < work.candidates.length) return await next(service, job, work, "prepare", "searching");
    return await fail(service, job, work, "not_enough_info");
  }
  work.diagnosis = candidate;
  work.evidence = { topic: ev.topic, model: ev.model, domains: ev.domains, passages: ev.passages,
                    sources: ev.sources, missing_evidence: ev.missing_evidence, conflicts: ev.conflicts };
  return await next(service, job, work, "write", "writing");
}

function sourceParts(work: Work, pdf: Part | null): { parts: Part[]; label: string; text?: string } {
  if (pdf) return { parts: [pdf], label: "the guideline PDF the player uploaded (attached). Use ONLY this PDF." };
  return { parts: [], label: "passages retrieved from Curion's medical library (Harrison's Principles of Internal Medicine and indexed clinical guidelines). Use ONLY these passages.",
           text: evidenceText(work.evidence!) };
}

async function write(service: SupabaseClient, key: string, job: Job, work: Work, pdf: Part | null) {
  const src = sourceParts(work, pdf);
  const { json: raw } = await geminiJSON(key, {
    system: CASE_SYSTEM, temperature: 0.6, maxTokens: 24576, timeoutMs: 130_000,
    parts: [...src.parts, { text: casePrompt({
      mode: job.mode, diagnosis: work.diagnosis!, symptom: job.mode === "symptom" ? job.topic : undefined,
      levelBrief: LEVEL_BRIEF[work.level!], minutes: job.minutes, sourceLabel: src.label, sourceText: src.text,
      brief: job.brief ?? undefined,
    }) }],
  }, work.spend!);
  if (raw.insufficient === true) {
    if (pdf && job.mode === "symptom" && (work.ci ?? 0) + 1 < (work.candidates?.length ?? 0)) {
      work.ci = (work.ci ?? 0) + 1;
      work.diagnosis = work.candidates![work.ci];
      return await next(service, job, work, "write", "writing");
    }
    return await fail(service, job, work, pdf ? "pdf_not_covering" : "not_enough_info");
  }
  await save(service, job, { stage: "findings" }, work);
  work.sourceNotes = typeof raw.source_notes === "string" ? raw.source_notes.slice(0, 2000) : undefined;
  const c = finishDraft(raw, job, work);
  const problems = validateCase(c);
  work.draft = c;
  if (problems.length) { work.problems = problems; return await next(service, job, work, "fix", "findings"); }
  return await next(service, job, work, "review", "safety");
}

/** normalize + the diagnosis in its menu + a title that never names the diagnosis. */
function finishDraft(raw: Record<string, unknown>, job: Job, work: Work): Record<string, unknown> {
  const c = normalizeCase(raw, { jobId: job.id, level: work.level!, minutes: job.minutes, specialty: work.specialty });
  ensureDiagnosisInMenu(c);
  const dx = String((c.truth as Record<string, unknown>).diagnosis ?? work.diagnosis ?? "");
  if (titleLeaksDiagnosis(String(c.title), dx) || titleLeaksDiagnosis(String(c.title), work.diagnosis ?? "")) {
    c.title = fallbackTitle(String((c.intro as Record<string, unknown>).chief_complaint ?? ""));
  }
  return c;
}

async function repairCall(key: string, job: Job, work: Work, pdf: Part | null, issues: string[]): Promise<Record<string, unknown>> {
  const src = sourceParts(work, pdf);
  const { json: raw } = await geminiJSON(key, {
    system: REPAIR_SYSTEM, temperature: 0.3, maxTokens: 24576, timeoutMs: 130_000,
    parts: [...src.parts,
      { text: `SOURCE: ${src.label}${src.text ? `\n--- SOURCE PASSAGES ---\n${src.text}\n--- END ---` : ""}` },
      { text: `PROBLEMS TO FIX:\n- ${issues.join("\n- ")}\n\nCASE JSON:\n${JSON.stringify(stripServer(work.draft!))}` }],
  }, work.spend!);
  return finishDraft(raw, job, work);
}

async function fix(service: SupabaseClient, key: string, job: Job, work: Work, pdf: Part | null) {
  const c = await repairCall(key, job, work, pdf, work.problems ?? []);
  const problems = validateCase(c);
  if (problems.length) {
    logEvent("warn", "user_case_invalid", { job_id: job.id, problems });
    return await fail(service, job, work, "generation_failed");
  }
  work.draft = c; work.problems = [];
  return await next(service, job, work, "review", "safety");
}

async function review(service: SupabaseClient, key: string, job: Job, work: Work, pdf: Part | null) {
  const c = work.draft!;
  let critical: string[] = [];
  if (pdf) {
    const { json: r } = await geminiJSON(key, {
      system: PDF_REVIEW_SYSTEM, temperature: 0.1, maxTokens: 8192, timeoutMs: 120_000,
      parts: [pdf, { text: `CASE JSON:\n${JSON.stringify(stripServer(c))}` }],
    }, work.spend!);
    const corrections = Array.isArray(r.corrections) ? r.corrections as never[] : [];
    applyCorrections(c, corrections);
    critical = (Array.isArray(r.critical_errors) ? r.critical_errors as { description?: string; safety_critical?: boolean; field_path?: string }[] : [])
      .filter((e) => e.safety_critical).map((e) => `${e.field_path ? `${e.field_path}: ` : ""}${e.description ?? ""}`);
  } else {
    const r = await reviewCase({
      caseRow: stripServer(c), specialty: String((c.intro as Record<string, unknown>).specialty ?? "General Medicine"),
      topic: work.diagnosis!, audience: LEVEL_LABEL[work.level!], evidence: work.evidence!,
    });
    if (r.input_tokens || r.output_tokens) {
      work.spend!.push({ kind: "tokens", model: r.model || models()[0], inputTokens: r.input_tokens ?? 0, outputTokens: r.output_tokens ?? 0 });
    }
    applyCorrections(c, (r.corrections ?? []).filter((x) => x.current_text_found !== false));
    if (r.has_critical_safety_error || r.verdict === "blocked_critical_safety") {
      critical = (r.critical_errors ?? []).filter((e) => e.safety_critical)
        .map((e) => `${e.field_path ? `${e.field_path}: ` : ""}${e.description}`);
      if (!critical.length) critical = ["The safety reviewer blocked this case: re-check treatment and medication against the source."];
    }
  }
  ensureDiagnosisInMenu(c);
  work.draft = c;
  if (critical.length || validateCase(c).length) {
    work.critical = [...critical, ...validateCase(c)];
    return await next(service, job, work, "repair", "safety");
  }
  return await finish(service, job, work);
}

async function repair(service: SupabaseClient, key: string, job: Job, work: Work, pdf: Part | null) {
  const c = await repairCall(key, job, work, pdf, work.critical ?? []);
  if (validateCase(c).length) return await fail(service, job, work, "safety_failed");
  work.draft = c;
  return await finish(service, job, work);
}

/** The case without fields only this function uses. */
function stripServer(c: Record<string, unknown>): Record<string, unknown> {
  const { slug: _s, is_published: _p, ...rest } = c;
  return rest;
}

// ---- 3. Save / fail ----------------------------------------------------------------
async function finish(service: SupabaseClient, job: Job, work: Work) {
  const c = work.draft!;
  // Deleted while writing → don't save, don't charge.
  const { data: still } = await service.from("user_cases").select("id").eq("id", job.id).maybeSingle();
  if (!still) { await cleanup(service, job, work); return; }

  const guidelines = work.evidence
    ? `Sources: ${sourceList(work.evidence)}\n\n${evidenceText(work.evidence, 12_000)}`
    : `Source: the player's uploaded guideline PDF (deleted after writing).\n\n${work.sourceNotes ?? ""}`;
  const { data: saved, error } = await service.from("simulator_cases").insert({
    slug: c.slug, title: c.title, difficulty: c.difficulty, est_minutes: job.minutes,
    intro: withCast(c.intro as Record<string, unknown>, String(c.title ?? ""), String(c.slug ?? job.id)), truth: c.truth, rubric: c.rubric, is_published: false, is_free: false,
    owner_id: job.user_id, countdown_minutes: job.minutes, guidelines: guidelines.slice(0, 20_000),
  }).select("id").single();
  if (error || !saved) {
    logEvent("error", "user_case_save_failed", { job_id: job.id, msg: error?.message });
    return await fail(service, job, work, "generation_failed");
  }

  let credits = 0;
  if (work.charge !== false) {
    const r = await chargeCredits(service, job.user_id, "user_case", { extra: work.spend }, `usercase:${job.id}`);
    credits = Math.round(r.usd * 100 * 100) / 100;
  }
  const dx = String((c.truth as Record<string, unknown>).diagnosis ?? work.diagnosis ?? "");
  const done: Work = { step: undefined, level: work.level };   // drop the passages / draft
  await service.from("user_cases").update({
    status: "ready", stage: "done", case_id: saved.id, difficulty: LEVEL_LABEL[work.level!],
    diagnosis: dx, credits_used: credits, work: done, updated_at: new Date().toISOString(),
  }).eq("id", job.id);
  logEvent("info", "user_case_ready", { job_id: job.id, user_id: job.user_id, credits, source: job.source });
  await cleanup(service, job, work);
  await pushToUser(service, job.user_id, {
    id: job.id, title: "Your case is ready",
    body: `“${String(c.title)}” is waiting for you in My cases.`,
  });
}

async function fail(service: SupabaseClient, job: Job, work: Work, code: string) {
  await service.from("user_cases").update({
    status: "failed", stage: "failed", error_code: code, error_message: ERRORS[code] ?? ERRORS.generation_failed,
    work: { level: work.level }, updated_at: new Date().toISOString(),
  }).eq("id", job.id);
  logEvent("info", "user_case_failed", { job_id: job.id, user_id: job.user_id, code });
  await cleanup(service, job, work);
}

/** The uploaded PDF never outlives the generation (and nor does its Gemini copy). */
async function cleanup(service: SupabaseClient, job: Job, work: Work & { pdfPath?: string; geminiFileName?: string }) {
  const key = Deno.env.get("GEMINI_API_KEY") ?? "";
  if (work.pdfPath) await service.storage.from(BUCKET).remove([work.pdfPath]).catch(() => {});
  await deleteGeminiFile(key, work.geminiFileName);
  // Anything else this player left in the bucket (an abandoned upload) older than an hour.
  try {
    const { data } = await service.storage.from(BUCKET).list(job.user_id, { limit: 100 });
    const old = (data ?? []).filter((f) => f.created_at && Date.parse(f.created_at) < Date.now() - 3600_000)
      .map((f) => `${job.user_id}/${f.name}`);
    if (old.length) await service.storage.from(BUCKET).remove(old);
  } catch { /* best effort */ }
}
