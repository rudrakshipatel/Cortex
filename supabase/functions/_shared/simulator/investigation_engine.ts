// =============================================================================
// Cortex — Investigation Result Engine
//
// A GENERIC, case-agnostic resolver for investigation results. Instead of the
// author pre-writing a result for every possible test, each case provides only:
//
//   • scenario    — the full clinical scenario / ground-truth narrative
//   • guidelines  — the clinical guideline text the case is built on
//
// When a player orders an investigation the case did NOT explicitly author, this
// engine clinically INFERS the result from the scenario + guidelines + patient
// context + previous findings, using Gemini (server-side, via the Model Router's
// "investigation" role). Authored results always win; this only fills the gaps.
//
// Hard rules (enforced in the prompt AND defensively in code):
//   • Never invent a finding that contradicts the case.
//   • Never reveal the diagnosis just because a test was ordered.
//   • Never fabricate an abnormality just because a test is "classically"
//     associated with the disease — reflect realistic practice + what the case
//     actually supports.
//   • Stay consistent with previous investigations and the patient's picture.
//   • Concise, clinically realistic, no explanation aimed at the player.
//   • For imaging abnormalities, return a structured `imageGenerationPrompt`
//     (the reasoning layer never generates the image itself).
//
// Output is strict JSON; a failure/low-confidence/empty result degrades safely
// to a concise "within normal limits" so the sim never breaks or leaks.
// =============================================================================

import type { InvestigationResult, InvestigationCategory, VitalSigns } from "./patient_state.ts";
import type { ModelRouter, ModelRequest } from "./model_router.ts";

// ---- The strict JSON contract the model must return ------------------------

export type InvEngineCategory =
  | "ECG" | "X-RAY" | "LABS" | "URINE" | "CT" | "MRI" | "ULTRASOUND" | "MICRO" | "OTHER";
export type InvEngineStatus = "normal" | "abnormal" | "pending" | "not_applicable";
export type InvEngineRelevance = "not_relevant" | "relevant" | "highly_relevant";
export type InvEngineConfidence = "low" | "medium" | "high";

export interface InvestigationEngineResult {
  investigation: string;
  category: InvEngineCategory;
  status: InvEngineStatus;
  clinical_relevance: InvEngineRelevance;
  result: { summary: string; details: string[] };
  image: { required: boolean; imageGenerationPrompt: string | null };
  confidence: InvEngineConfidence;
}

// ---- What the engine needs to resolve one investigation --------------------

export interface InvestigationInferenceInput {
  /** Normalised request key (e.g. "ecg") or the raw free-text request. */
  key: string;
  /** Display/requested name of the investigation (what the player asked for). */
  requestedName: string;
  patient: { name?: string; age?: number; sex?: string; complaint?: string; vitals?: VitalSigns };
  /** The correct diagnosis — used ONLY to keep results consistent; NEVER revealed. */
  correctDiagnosis: string;
  /** Results already resulted this encounter (for consistency). */
  previousInvestigations: { name: string; result: string; abnormal?: boolean }[];
  /** Exam findings gathered so far (for consistency). */
  examFindings: { system: string; finding: string; abnormal?: boolean }[];
}

/** The async hook the Simulation Engine calls for an unauthored investigation.
 *  Returns a stored-shape result, or null to fall back to the deterministic path. */
export type InvestigationInference = (input: InvestigationInferenceInput) => Promise<InvestigationResult | null>;

// ---- Category mapping ------------------------------------------------------

const IMAGING: InvEngineCategory[] = ["X-RAY", "CT", "MRI", "ULTRASOUND"];

function toInternalCategory(c: InvEngineCategory): InvestigationCategory {
  switch (c) {
    case "ECG":        return "ecg";
    case "X-RAY":      return "xray";
    case "LABS":       return "bloods";
    case "URINE":      return "urine";
    case "CT":         return "ct";
    case "MRI":        return "mri";
    case "ULTRASOUND": return "ultrasound";
    case "MICRO":      return "micro";
    default:           return "other";
  }
}

// ---- Prompt ----------------------------------------------------------------

const SYSTEM_PROMPT = [
  "You are the Investigation Result Engine for a clinical simulator.",
  "A medical trainee has ordered ONE investigation on a simulated patient. Determine the result that investigation would realistically return for THIS patient, using only the case scenario, the clinical guideline, the patient context, and the previous findings provided.",
  "",
  "RULES (follow exactly):",
  "1. Clinical accuracy first, then consistency with the case scenario, then consistency with previous findings. Be concise and realistic — the way a real report reads.",
  "2. Report ONLY objective, observed findings — what the test or image literally shows: morphology, location, size/measurements, density/signal, and numeric values. NEVER state, name, or imply the diagnosis or the underlying condition/etiology, and NEVER use interpretive phrasing that points to a named condition — no 'consistent with <condition>', 'suggestive of', 'in keeping with', 'likely <disease>', 'c/w', and no etiology labels (e.g. say 'smooth focal narrowing of the distal oesophagus', NEVER 'peptic stricture'; say 'diffuse ST elevation', NEVER 'pericarditis'). Describe the abnormality; let the trainee interpret it. The diagnosis is given to you ONLY so your findings stay consistent with it.",
  "3. NEVER invent a finding that contradicts the scenario or the previous findings.",
  "4. Do NOT fabricate an abnormality just because a test is classically associated with the suspected disease. Only report an abnormality when the scenario and guideline actually support that this patient would show it. Many ordered tests are normal — say so.",
  "5. Decide clinical_relevance: 'highly_relevant' (central to this presentation), 'relevant' (reasonable to order, may be normal), or 'not_relevant' (not indicated here).",
  "6. For LABS: give the actual clinically relevant values/findings and flag abnormalities. For ECG: give an ECG interpretation appropriate to the case. For imaging (X-RAY/CT/MRI/ULTRASOUND): decide whether it is (a) not diagnostically necessary → a normal/non-significant result, (b) relevant but expected normal → a concise normal interpretation, or (c) relevant and expected abnormal → the abnormal interpretation.",
  "6a. For a CBC / Full Blood Count, list the `details` values in THIS fixed order: Haemoglobin first, then White Cell Count (WBC), then Platelets, then any differential or other indices last (neutrophils, lymphocytes, etc.). Always include Haemoglobin, WBC and Platelets even when normal.",
  "7. IMAGE: set image.required=true ONLY for an IMAGING investigation (X-RAY/CT/MRI/ULTRASOUND) whose status is 'abnormal'. Then write a structured, neutral imageGenerationPrompt describing the radiographic findings for an image-generation service — realistic anatomy and positioning, and explicitly: no labels, arrows, text, diagnosis names, or annotations. Otherwise image.required=false and imageGenerationPrompt=null. NEVER attach an image for LABS or ECG.",
  "8. Keep result.summary to one line — a brief OBJECTIVE description of the key finding(s), not a diagnostic impression. result.details is a few short bullet strings, each a DISTINCT finding: never restate the same finding in different words, and omit filler. Include only the findings that matter.",
  "",
  "Return ONLY a strict JSON object matching this schema (no prose, no markdown):",
  `{"investigation":string,"category":"ECG"|"X-RAY"|"LABS"|"URINE"|"CT"|"MRI"|"ULTRASOUND"|"MICRO"|"OTHER","status":"normal"|"abnormal"|"pending"|"not_applicable","clinical_relevance":"not_relevant"|"relevant"|"highly_relevant","result":{"summary":string,"details":string[]},"image":{"required":boolean,"imageGenerationPrompt":string|null},"confidence":"low"|"medium"|"high"}`,
].join("\n");

function buildUserMessage(input: InvestigationInferenceInput, scenario: string, guidelines: string): string {
  const v = input.patient.vitals;
  const vitals = v
    ? [
        v.hr != null ? `HR ${v.hr}` : null,
        v.sbp != null && v.dbp != null ? `BP ${v.sbp}/${v.dbp}` : null,
        v.rr != null ? `RR ${v.rr}` : null,
        v.spo2 != null ? `SpO2 ${v.spo2}%` : null,
        v.tempC != null ? `Temp ${v.tempC}°C` : null,
      ].filter(Boolean).join(", ")
    : "";
  const prev = input.previousInvestigations.length
    ? input.previousInvestigations.map((r) => `- ${r.name}: ${r.result}`).join("\n")
    : "(none yet)";
  const exam = input.examFindings.length
    ? input.examFindings.map((f) => `- ${f.system}: ${f.finding}`).join("\n")
    : "(none performed yet)";
  return [
    `CASE SCENARIO (ground truth — the result must be consistent with this):`,
    scenario || "(not provided)",
    "",
    `CLINICAL GUIDELINE (fill gaps from this; never contradict the scenario):`,
    guidelines || "(not provided)",
    "",
    `CORRECT DIAGNOSIS (for your consistency only — NEVER reveal or name it): ${input.correctDiagnosis || "(unspecified)"}`,
    "",
    `PATIENT: ${input.patient.name ?? "Patient"}, ${input.patient.age ?? "?"}y ${input.patient.sex ?? ""}`.trim(),
    `PRESENTING COMPLAINT: ${input.patient.complaint || "(unspecified)"}`,
    vitals ? `CURRENT VITALS: ${vitals}` : "",
    "",
    `EXAM FINDINGS SO FAR:`,
    exam,
    "",
    `PREVIOUS INVESTIGATIONS THIS ENCOUNTER (stay consistent):`,
    prev,
    "",
    `INVESTIGATION REQUESTED: ${input.requestedName}`,
    "",
    `Return the strict JSON result now.`,
  ].filter((l) => l !== "").join("\n");
}

export function buildInvestigationRequest(
  input: InvestigationInferenceInput, scenario: string, guidelines: string,
): ModelRequest {
  return {
    system: SYSTEM_PROMPT,
    messages: [{ role: "user", content: buildUserMessage(input, scenario, guidelines) }],
    json: true,
    temperature: 0.2,
  };
}

// ---- Parse + validate ------------------------------------------------------

const CATEGORIES: InvEngineCategory[] = ["ECG", "X-RAY", "LABS", "URINE", "CT", "MRI", "ULTRASOUND", "MICRO", "OTHER"];

function str(v: unknown, d = ""): string { return typeof v === "string" ? v : d; }
function strArray(v: unknown): string[] {
  return Array.isArray(v) ? v.filter((x): x is string => typeof x === "string" && x.trim().length > 0) : [];
}

/** Parse the model's JSON into the strict schema, defaulting anything missing. */
export function parseInvestigationOutput(json: unknown, requestedName: string): InvestigationEngineResult {
  const o = (json ?? {}) as Record<string, unknown>;
  const rawCat = str(o.category).toUpperCase().replace(/\s+/g, "-");
  const category = (CATEGORIES.includes(rawCat as InvEngineCategory) ? rawCat : "OTHER") as InvEngineCategory;

  const rawStatus = str(o.status).toLowerCase();
  const status: InvEngineStatus =
    rawStatus === "abnormal" || rawStatus === "pending" || rawStatus === "not_applicable" ? rawStatus : "normal";

  const rawRel = str(o.clinical_relevance).toLowerCase();
  const clinical_relevance: InvEngineRelevance =
    rawRel === "highly_relevant" || rawRel === "not_relevant" ? rawRel : "relevant";

  const rawConf = str(o.confidence).toLowerCase();
  const confidence: InvEngineConfidence =
    rawConf === "high" || rawConf === "low" ? rawConf : "medium";

  const resObj = (o.result ?? {}) as Record<string, unknown>;
  const summary = str(resObj.summary).trim();
  const details = strArray(resObj.details);

  const imgObj = (o.image ?? {}) as Record<string, unknown>;
  let imageRequired = imgObj.required === true;
  let imagePrompt = str(imgObj.imageGenerationPrompt).trim() || null;

  // Defensive guards: images only for ABNORMAL IMAGING; never for labs/ECG.
  if (!(IMAGING.includes(category) && status === "abnormal")) {
    imageRequired = false;
    imagePrompt = null;
  }
  if (imageRequired && !imagePrompt) {
    // Model asked for an image but gave no prompt — synthesize a safe, neutral one.
    imagePrompt =
      `Generate a medically realistic ${str(o.investigation, requestedName)} demonstrating: ${summary}. ` +
      `Maintain realistic anatomy and positioning. Do not add labels, arrows, text, diagnosis names, or annotations.`;
  }

  return {
    investigation: str(o.investigation, requestedName).trim() || requestedName,
    category,
    status,
    clinical_relevance,
    result: { summary: summary || "No significant abnormality detected.", details },
    image: { required: imageRequired, imageGenerationPrompt: imagePrompt },
    confidence,
  };
}

/** A concise one-string result for the chart/reply (summary + bullet details). */
export function flattenResult(r: InvestigationEngineResult): string {
  const d = r.result.details.length ? ` ${r.result.details.join("; ")}.` : "";
  return `${r.result.summary}${d}`.trim();
}

/** Map the strict schema → the engine's stored InvestigationResult shape. */
export function toInvestigationResult(key: string, r: InvestigationEngineResult): InvestigationResult {
  return {
    key,
    name: r.investigation,
    category: toInternalCategory(r.category),
    result: flattenResult(r),
    abnormal: r.status === "abnormal",
    critical: r.status === "abnormal" && r.clinical_relevance === "highly_relevant",
    available: true,
    turnaroundMin: 0,
    summary: r.result.summary,
    details: r.result.details,
    clinicalRelevance: r.clinical_relevance,
    status: r.status,
    confidence: r.confidence,
    imageRequired: r.image.required,
    imageGenerationPrompt: r.image.imageGenerationPrompt ?? undefined,
    inferred: true,
  };
}

// ---- Factory: bind a router + the case's scenario/guidelines ---------------

/** Build the async inference hook for one case. Returns undefined when the case
 *  has neither a scenario nor a guideline (nothing to infer from → keep the
 *  deterministic path). */
export function makeInvestigationInference(
  router: ModelRouter,
  opts: { scenario?: string; guidelines?: string },
): InvestigationInference | undefined {
  const scenario = (opts.scenario ?? "").trim();
  const guidelines = (opts.guidelines ?? "").trim();
  if (!scenario && !guidelines) return undefined;

  return async (input: InvestigationInferenceInput): Promise<InvestigationResult | null> => {
    try {
      const req = buildInvestigationRequest(input, scenario, guidelines);
      const res = await router.run("investigation", req);
      const parsed = parseInvestigationOutput(res.json ?? safeParse(res.text), input.requestedName);
      return toInvestigationResult(input.key, parsed);
    } catch (e) {
      console.error("investigation inference failed", String(e));
      return null;   // fall back to the deterministic resolver
    }
  };
}

function safeParse(text: string): unknown {
  try {
    const m = text.match(/\{[\s\S]*\}/);
    return m ? JSON.parse(m[0]) : {};
  } catch { return {}; }
}
