// =============================================================================
// Cortex — Examination & Investigation Module
//
// The DETERMINISTIC source of truth for physical-examination findings and
// investigation results. Findings/results come ONLY from the case's authored
// data (or a fixed "unremarkable" rule) — never from an LLM. A low-cost model
// may optionally map an unusual free-text request onto a known catalog KEY, but
// it can never generate or alter a finding/result.
// =============================================================================

import type {
  ExamFinding, ExamTechnique, InvestigationResult, InvestigationCategory,
} from "./patient_state.ts";
import type { CaseTruth } from "./deterministic.ts";
import type { ModelRequest } from "./model_router.ts";

// ---- Examination taxonomy --------------------------------------------------

export const EXAM_TECHNIQUES: ExamTechnique[] =
  ["inspection", "palpation", "percussion", "auscultation", "special", "general"];

export const EXAM_SYSTEMS = [
  "General", "Cardiovascular", "Respiratory", "Abdominal", "Neurological",
  "Musculoskeletal", "Head & Neck", "Skin", "Genitourinary", "Psychiatric",
] as const;
export type ExamSystem = (typeof EXAM_SYSTEMS)[number] | string;

/** A standard manoeuvre the student can request. Used to interpret requests and
 *  to validate them; the FINDING itself only ever comes from the case. */
export interface ExamManoeuvre {
  system: ExamSystem;
  technique: ExamTechnique;
  label: string;
  aliases: string[];
}

export const STANDARD_EXAM_MANOEUVRES: ExamManoeuvre[] = [
  { system: "General", technique: "general", label: "General inspection", aliases: ["general", "end of bed", "look at the patient", "appearance"] },
  { system: "Cardiovascular", technique: "inspection", label: "Praecordium inspection", aliases: ["look at chest", "scars", "praecordium"] },
  { system: "Cardiovascular", technique: "palpation", label: "Apex beat / heaves / thrills", aliases: ["apex", "heave", "thrill", "feel the chest"] },
  { system: "Cardiovascular", technique: "auscultation", label: "Heart sounds", aliases: ["listen to the heart", "heart sounds", "auscultate heart", "murmur"] },
  { system: "Respiratory", technique: "inspection", label: "Chest inspection", aliases: ["look at chest", "chest expansion", "respiratory effort"] },
  { system: "Respiratory", technique: "percussion", label: "Chest percussion", aliases: ["percuss the chest", "percussion note"] },
  { system: "Respiratory", technique: "auscultation", label: "Breath sounds", aliases: ["listen to the lungs", "auscultate chest", "breath sounds", "crackles", "wheeze"] },
  { system: "Abdominal", technique: "inspection", label: "Abdominal inspection", aliases: ["look at the abdomen", "distension"] },
  { system: "Abdominal", technique: "palpation", label: "Abdominal palpation", aliases: ["palpate the abdomen", "tenderness", "feel the belly", "organomegaly"] },
  { system: "Abdominal", technique: "percussion", label: "Abdominal percussion", aliases: ["percuss the abdomen", "shifting dullness"] },
  { system: "Abdominal", technique: "auscultation", label: "Bowel sounds", aliases: ["listen to the abdomen", "bowel sounds"] },
  { system: "Neurological", technique: "special", label: "Neurological examination", aliases: ["neuro exam", "power", "reflexes", "cranial nerves", "sensation", "tone", "coordination"] },
  { system: "Neurological", technique: "inspection", label: "GCS / conscious level", aliases: ["gcs", "conscious level", "avpu", "responsiveness"] },
  { system: "Neurological", technique: "special", label: "Meningism (Kernig / Brudzinski / neck stiffness)", aliases: ["kernig", "brudzinski", "neck stiffness", "meningism"] },
  { system: "Cardiovascular", technique: "palpation", label: "Peripheral pulses / oedema / cap refill", aliases: ["pulses", "peripheral pulses", "oedema", "edema", "capillary refill", "cap refill"] },
  { system: "Cardiovascular", technique: "inspection", label: "JVP", aliases: ["jvp", "jugular venous pressure", "neck veins"] },
  { system: "Abdominal", technique: "special", label: "Murphy's sign", aliases: ["murphy", "murphy's sign"] },
  { system: "Abdominal", technique: "special", label: "Rebound / guarding / peritonism", aliases: ["rebound", "guarding", "peritonism", "rigidity"] },
  { system: "Musculoskeletal", technique: "inspection", label: "Joint inspection", aliases: ["look at the joint", "swelling", "deformity", "erythema"] },
  { system: "Musculoskeletal", technique: "palpation", label: "Joint palpation", aliases: ["palpate the joint", "joint tenderness", "effusion", "warmth"] },
  { system: "Musculoskeletal", technique: "special", label: "Range of movement / special joint tests", aliases: ["range of movement", "rom", "move the joint", "straight leg raise", "special test"] },
  { system: "Skin", technique: "inspection", label: "Skin inspection", aliases: ["look at the skin", "rash", "lesion", "wound", "ulcer"] },
  { system: "Head & Neck", technique: "inspection", label: "ENT / lymph nodes / thyroid", aliases: ["ent", "throat", "ears", "lymph nodes", "lymphadenopathy", "thyroid", "neck lumps"] },
  { system: "Genitourinary", technique: "special", label: "Genitourinary examination", aliases: ["pr exam", "per rectal", "genital exam", "pv exam", "bimanual"] },
  { system: "Psychiatric", technique: "special", label: "Mental state examination", aliases: ["mental state", "mse", "mood", "affect", "thought", "risk assessment"] },
];

// ---- Investigation catalog -------------------------------------------------

export interface InvestigationSpec {
  key: string;
  name: string;
  category: InvestigationCategory;
  turnaroundMin: number;   // sim-time to result
  aliases: string[];
}

/** Standard tests with sensible default turnarounds. Cases can override result,
 *  turnaround and availability; a case that doesn't define a result gets a fixed
 *  "unremarkable" default (a deterministic rule, not an LLM guess). */
export const STANDARD_INVESTIGATIONS: InvestigationSpec[] = [
  { key: "fbc", name: "Full blood count", category: "bloods", turnaroundMin: 30, aliases: ["cbc", "full blood count", "blood count"] },
  { key: "ue", name: "Urea & electrolytes", category: "bloods", turnaroundMin: 30, aliases: ["u&e", "renal function", "kidney function", "electrolytes"] },
  { key: "lft", name: "Liver function tests", category: "bloods", turnaroundMin: 30, aliases: ["lfts", "liver function"] },
  { key: "crp", name: "C-reactive protein", category: "bloods", turnaroundMin: 30, aliases: ["crp", "inflammatory markers"] },
  { key: "troponin", name: "Troponin", category: "bloods", turnaroundMin: 60, aliases: ["trop", "cardiac enzymes"] },
  { key: "ddimer", name: "D-dimer", category: "bloods", turnaroundMin: 45, aliases: ["d dimer", "d-dimer"] },
  { key: "abg", name: "Arterial blood gas", category: "bloods", turnaroundMin: 10, aliases: ["abg", "blood gas"] },
  { key: "glucose", name: "Capillary glucose", category: "bloods", turnaroundMin: 2, aliases: ["bm", "blood sugar", "glucose"] },
  { key: "urinalysis", name: "Urinalysis", category: "urine", turnaroundMin: 5, aliases: ["urine dip", "urine dipstick", "urinalysis"] },
  { key: "ecg", name: "12-lead ECG", category: "ecg", turnaroundMin: 3, aliases: ["ecg", "ekg", "12 lead"] },
  { key: "cxr", name: "Chest X-ray", category: "xray", turnaroundMin: 20, aliases: ["chest x-ray", "chest xray", "cxr"] },
  { key: "axr", name: "Abdominal X-ray", category: "xray", turnaroundMin: 20, aliases: ["abdominal x-ray", "axr"] },
  { key: "us_abdo", name: "Abdominal ultrasound", category: "ultrasound", turnaroundMin: 40, aliases: ["ultrasound abdomen", "abdo us"] },
  { key: "echo", name: "Echocardiogram", category: "ultrasound", turnaroundMin: 60, aliases: ["echo", "echocardiogram"] },
  { key: "ct_head", name: "CT head", category: "ct", turnaroundMin: 45, aliases: ["ct brain", "ct head"] },
  { key: "ctpa", name: "CT pulmonary angiogram", category: "ct", turnaroundMin: 60, aliases: ["ctpa", "ct pe"] },
  { key: "mri", name: "MRI", category: "mri", turnaroundMin: 120, aliases: ["mri"] },
  // Bloods
  { key: "lactate", name: "Serum lactate", category: "bloods", turnaroundMin: 10, aliases: ["lactate", "serum lactate"] },
  { key: "vbg", name: "Venous blood gas", category: "bloods", turnaroundMin: 10, aliases: ["vbg", "venous gas"] },
  { key: "coag", name: "Coagulation screen", category: "bloods", turnaroundMin: 45, aliases: ["coag", "clotting", "inr", "pt", "aptt"] },
  { key: "bnp", name: "BNP", category: "bloods", turnaroundMin: 60, aliases: ["bnp", "nt-probnp", "natriuretic peptide"] },
  { key: "amylase", name: "Amylase / lipase", category: "bloods", turnaroundMin: 30, aliases: ["amylase", "lipase", "pancreatic enzymes"] },
  { key: "tft", name: "Thyroid function", category: "bloods", turnaroundMin: 60, aliases: ["tft", "tfts", "thyroid function", "tsh"] },
  { key: "hba1c", name: "HbA1c", category: "bloods", turnaroundMin: 60, aliases: ["hba1c", "glycated haemoglobin"] },
  { key: "bhcg", name: "Serum β-hCG", category: "bloods", turnaroundMin: 30, aliases: ["hcg", "beta hcg", "pregnancy test", "b-hcg"] },
  { key: "group_save", name: "Group & save / crossmatch", category: "bloods", turnaroundMin: 45, aliases: ["group and save", "crossmatch", "g&s"] },
  { key: "blood_culture", name: "Blood cultures", category: "micro", turnaroundMin: 1440, aliases: ["blood culture", "blood cultures", "cultures"] },
  // Micro
  { key: "urine_culture", name: "Urine culture (MC&S)", category: "micro", turnaroundMin: 1440, aliases: ["urine culture", "msu", "mc&s"] },
  { key: "wound_swab", name: "Wound swab (MC&S)", category: "micro", turnaroundMin: 1440, aliases: ["wound swab", "swab"] },
  { key: "csf", name: "CSF analysis (LP)", category: "micro", turnaroundMin: 90, aliases: ["lp", "lumbar puncture", "csf"] },
  // Imaging
  { key: "us_doppler", name: "Venous Doppler ultrasound", category: "ultrasound", turnaroundMin: 45, aliases: ["doppler", "leg doppler", "venous duplex", "dvt scan"] },
  { key: "us_pelvis", name: "Pelvic ultrasound", category: "ultrasound", turnaroundMin: 45, aliases: ["pelvic ultrasound", "us pelvis", "transvaginal"] },
];

const UNREMARKABLE = "No significant abnormality detected for this patient.";

// ---- Examination resolution (deterministic) --------------------------------

const EXAM_UNREMARKABLE = "Examination unremarkable — no abnormality detected.";

/** True when `system` is a recognised examination system (so we can return a
 *  deterministic "normal" default rather than silence). */
export function isKnownExamSystem(system: string): boolean {
  return (EXAM_SYSTEMS as readonly string[]).includes(system) ||
    STANDARD_EXAM_MANOEUVRES.some((m) => m.system === system);
}

/** The case's predefined findings for exactly what was performed — never anything
 *  else. If the case didn't author findings for a RECOGNISED system, a fixed
 *  "unremarkable" finding is returned (a deterministic rule, not an LLM guess),
 *  parallel to how unauthored investigations resolve "unremarkable". An
 *  unrecognised system returns nothing. Findings for other systems/techniques the
 *  student did NOT perform are never revealed. */
export function resolveExamFindings(truth: CaseTruth, system: string, technique?: ExamTechnique, maneuver?: string): ExamFinding[] {
  const forSystem = truth.examBySystem[system] ?? [];
  // 0) A SPECIFIC named manoeuvre / special test (Ortolani, Barlow, Murphy's,
  //    Kernig…). Return a finding the case authored for exactly that test — matched
  //    by its `maneuver` tag or by the test name appearing in the finding text.
  const mnorm = (maneuver ?? "").trim().toLowerCase();
  if (mnorm) {
    const byMan = forSystem.filter((f) =>
      (f.maneuver ?? "").trim().toLowerCase() === mnorm ||
      (mnorm.length > 3 && (f.finding ?? "").toLowerCase().includes(mnorm)));
    if (byMan.length) return byMan;
  }
  // 1) Findings explicitly authored for this exact technique.
  if (technique) {
    const exact = forSystem.filter((f) => f.technique === technique);
    if (exact.length) return exact;
  }
  // 2) Generic (untagged) system findings describe that system's exam. The core
  //    inspection / palpation / percussion / auscultation pass (and the full exam)
  //    reveals them — e.g. a pericardial friction rub is heard on AUSCULTATION, so
  //    auscultating the heart must surface it rather than saying "unremarkable".
  //    A targeted special maneuver (clubbing, Murphy's, JVP…) does NOT echo the
  //    whole system blurb unless the case authored a finding for that maneuver;
  //    anything the case didn't author resolves "unremarkable".
  const generic = forSystem.filter((f) => !f.technique);
  const coreTechnique = !technique ||
    ["general", "inspection", "palpation", "percussion", "auscultation"].includes(technique);
  if (coreTechnique && generic.length) return generic;
  // A specific special test the case didn't author → a clean, test-named negative
  // (reads like a real exam: "Ortolani test: no clunk / negative.").
  if (mnorm && isKnownExamSystem(system)) {
    return [{ system, technique, maneuver, finding: `${maneuver}: negative — no abnormality detected.`, abnormal: false }];
  }
  if (isKnownExamSystem(system)) {
    return [{ system, technique, finding: EXAM_UNREMARKABLE, abnormal: false }];
  }
  return [];
}

// ---- Investigation resolution (deterministic) ------------------------------

export interface InvestigationLookup {
  available: boolean;
  spec?: InvestigationSpec;
  /** The case-specific result (or the deterministic unremarkable default). */
  result?: InvestigationResult;
  reason?: string;
}

/** Validate + look up an investigation. Case truth wins; otherwise a known
 *  standard test resolves "unremarkable"; an unknown test is unavailable. */
export function lookupInvestigation(truth: CaseTruth, key: string): InvestigationLookup {
  const norm = key.trim().toLowerCase();
  const spec = STANDARD_INVESTIGATIONS.find((s) => s.key === norm);
  const authored = truth.investigations[key] ?? truth.investigations[norm];

  if (authored && authored.available === false) {
    return { available: false, spec, reason: "Not available for this case." };
  }
  if (authored) {
    return {
      available: true, spec,
      result: {
        ...authored,
        key: authored.key || norm,
        name: authored.name || spec?.name || norm,
        category: authored.category ?? spec?.category,
        turnaroundMin: authored.turnaroundMin ?? spec?.turnaroundMin ?? 0,
      },
    };
  }
  if (spec) {
    return {
      available: true, spec,
      result: {
        key: spec.key, name: spec.name, category: spec.category,
        result: UNREMARKABLE, abnormal: false, turnaroundMin: spec.turnaroundMin,
      },
    };
  }
  return { available: false, reason: "Unrecognised investigation." };
}

// ---- Optional NL interpreter (maps free text → catalog KEY only) -----------

export interface InterpretedRequest {
  kind: "exam" | "investigation" | "unknown";
  system?: string;
  technique?: ExamTechnique;
  key?: string;                        // investigation key
  confidence: "exact" | "fuzzy" | "model" | "none";
}

/** Strip filler words that break multi-word alias matching ("auscultate THE heart",
 *  "listen to HIS heart") so aliases match regardless of articles/possessives. */
const FILLER = /\b(the|a|an|his|her|their|patient'?s|some|please)\b/g;
function norm(s: string): string {
  return s.toLowerCase().replace(FILLER, " ").replace(/\s+/g, " ").trim();
}

/** Deterministic first-pass matcher — no LLM. Returns a confident match or none. */
export function interpretDeterministic(text: string): InterpretedRequest {
  const t = text.trim().toLowerCase();
  if (!t) return { kind: "unknown", confidence: "none" };
  const n = norm(t);
  const hit = (alias: string): boolean => { const na = norm(alias); return na.length > 1 && n.includes(na); };

  const inv = STANDARD_INVESTIGATIONS.find((s) =>
    s.key === t || s.name.toLowerCase() === t || s.aliases.some(hit));
  if (inv) return { kind: "investigation", key: inv.key, confidence: t === inv.key ? "exact" : "fuzzy" };

  const man = STANDARD_EXAM_MANOEUVRES.find((m) => norm(m.label) === n || m.aliases.some(hit));
  if (man) return { kind: "exam", system: man.system, technique: man.technique, confidence: "fuzzy" };

  const sys = EXAM_SYSTEMS.find((s) => hit(s));
  if (sys) return { kind: "exam", system: sys, confidence: "fuzzy" };

  return { kind: "unknown", confidence: "none" };
}

/** Build the constrained prompt for the optional model fallback. The model may
 *  ONLY choose from the provided keys/systems or answer "unknown". It is never
 *  asked for a finding or result. */
export function buildInterpreterRequest(text: string): ModelRequest {
  const examOptions = STANDARD_EXAM_MANOEUVRES.map((m) => `${m.system}/${m.technique}`);
  const invOptions = STANDARD_INVESTIGATIONS.map((s) => s.key);
  const system = [
    `You map a clinician's free-text action onto EXACTLY ONE known catalog entry.`,
    `You must NEVER invent a clinical finding or result — only classify the request.`,
    `Exam options (system/technique): ${JSON.stringify(examOptions)}`,
    `Investigation keys: ${JSON.stringify(invOptions)}`,
    `Reply with ONLY JSON: {"kind":"exam"|"investigation"|"unknown","system"?:string,"technique"?:string,"key"?:string}.`,
  ].join("\n");
  return { system, messages: [{ role: "user", content: text }], json: true, temperature: 0 };
}

/** Deterministic-first interpretation. The optional `invoke` (wired to the
 *  Model Router `nlu` role, e.g. Gemini Flash) is called ONLY when the
 *  deterministic matcher fails — so most requests cost zero LLM calls, and the
 *  model can only ever classify a request, never produce a finding. */
export async function interpretRequest(
  text: string,
  invoke?: (req: ModelRequest) => Promise<{ json?: unknown }>,
): Promise<InterpretedRequest> {
  const det = interpretDeterministic(text);
  if (det.confidence !== "none" || !invoke) return det;
  try {
    const res = await invoke(buildInterpreterRequest(text));
    return parseInterpreterModelOutput(res.json);
  } catch {
    return { kind: "unknown", confidence: "none" };
  }
}

export function parseInterpreterModelOutput(json: unknown): InterpretedRequest {
  const o = (json ?? {}) as Record<string, unknown>;
  const kind = o.kind === "exam" || o.kind === "investigation" ? o.kind : "unknown";
  if (kind === "unknown") return { kind: "unknown", confidence: "none" };
  return {
    kind,
    system: typeof o.system === "string" ? o.system : undefined,
    technique: typeof o.technique === "string" ? o.technique as ExamTechnique : undefined,
    key: typeof o.key === "string" ? o.key : undefined,
    confidence: "model",
  };
}
