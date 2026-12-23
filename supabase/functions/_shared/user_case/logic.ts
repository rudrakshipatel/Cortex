// =============================================================================
// Curion — Make Your Own Cases: pure helpers (no I/O, unit-tested)
// =============================================================================

export type Mode = "symptom" | "diagnosis";
/** "auto" = the player described the case in their own words; the topic check decides. */
export type InputMode = Mode | "auto";
export type DifficultyChoice = "medical_student" | "intern" | "resident" | "random";
export type Level = "medical_student" | "intern" | "resident";

export const LEVELS: Level[] = ["medical_student", "intern", "resident"];
export const MIN_MINUTES = 6;
export const MAX_MINUTES = 20;
export const DEFAULT_MINUTES = 15;
export const MAX_TOPIC_CHARS = 80;
/** A free description ("auto" mode) can be longer than a single term. */
export const MAX_BRIEF_CHARS = 400;
export const MAX_PDF_PAGES = 20;
export const MAX_PDF_BYTES = 15 * 1024 * 1024;

/** What the case card shows (simulator_cases.difficulty). */
export const LEVEL_LABEL: Record<Level, string> = {
  medical_student: "Medical student",
  intern: "Intern",
  resident: "Resident",
};

/** How each level shapes the case (sent to the case writer). */
export const LEVEL_BRIEF: Record<Level, string> = {
  medical_student:
    "MEDICAL STUDENT level: a classic, textbook presentation; a cooperative patient who gives a clear history; few comorbidities; the key findings point clearly to the diagnosis; standard first-line investigations and management.",
  intern:
    "INTERN level: a typical presentation with one or two realistic distractors (a comorbidity, a red-herring symptom or medication); the player must prioritise investigations and start correct first-line management safely.",
  resident:
    "RESIDENT level: an atypical or complicated presentation with several plausible differentials, relevant comorbidities and at least one complication or management trade-off; investigations need interpretation and management needs nuance (escalation, contraindications, monitoring).",
};

export const SPECIALTIES = [
  "Cardiology", "Neurology", "Psychiatry", "Ophthalmology", "Pulmonology", "Nephrology",
  "Gastroenterology", "Hepatology", "Orthopaedics", "Rheumatology", "Dermatology", "Endocrinology",
  "Haematology", "Oncology", "Infectious Diseases", "Urology", "Obstetrics & Gynaecology",
  "Paediatrics", "Emergency Medicine", "Surgery", "ENT", "General Medicine",
];

export interface GenerateInput {
  mode: InputMode;
  topic: string;
  difficulty: DifficultyChoice;
  language: "english";
  minutes: number;
  pdfPath: string | null;
  pdfName: string | null;
  /** The player accepted a "Did you mean…?" suggestion (skip the spelling check). */
  confirmed: boolean;
}

/** Validate and clean the request body. Returns an error message for the player, or the input. */
export function parseInput(body: Record<string, unknown>, uid: string): { error: string } | { input: GenerateInput } {
  const mode = body.mode ?? "auto";
  if (mode !== "symptom" && mode !== "diagnosis" && mode !== "auto") return { error: "Describe your case." };
  const topic = String(body.topic ?? "").replace(/\s+/g, " ").trim();
  if (topic.length < 2) return { error: mode === "symptom" ? "Type a symptom." : mode === "diagnosis" ? "Type a diagnosis." : "Describe your case." };
  const max = mode === "auto" ? MAX_BRIEF_CHARS : MAX_TOPIC_CHARS;
  if (topic.length > max) return { error: `Keep it under ${max} characters.` };
  const difficulty = body.difficulty;
  if (!["medical_student", "intern", "resident", "random"].includes(String(difficulty))) {
    return { error: "Choose a difficulty." };
  }
  if ((body.language ?? "english") !== "english") return { error: "Only English is available for now." };
  const minutes = Math.round(Number(body.minutes ?? DEFAULT_MINUTES));
  if (!Number.isFinite(minutes) || minutes < MIN_MINUTES || minutes > MAX_MINUTES) {
    return { error: `The case time must be ${MIN_MINUTES}–${MAX_MINUTES} minutes.` };
  }
  let pdfPath: string | null = null;
  if (body.pdf_path != null && body.pdf_path !== "") {
    pdfPath = String(body.pdf_path);
    // Only the caller's own folder in the private bucket, one level deep, a .pdf name.
    if (!new RegExp(`^${uid}/[A-Za-z0-9_-]{8,64}\\.pdf$`).test(pdfPath)) return { error: "That PDF upload isn't valid. Please upload it again." };
  }
  const pdfName = pdfPath ? String(body.pdf_name ?? "Guideline.pdf").slice(0, 120) : null;
  return {
    input: {
      mode, topic, difficulty: difficulty as DifficultyChoice, language: "english", minutes,
      pdfPath, pdfName, confirmed: body.confirmed === true,
    },
  };
}

/** Random → one of the three levels. `rand` is injectable for tests. */
export function resolveLevel(choice: DifficultyChoice, rand: () => number = Math.random): Level {
  if (choice !== "random") return choice;
  return LEVELS[Math.min(LEVELS.length - 1, Math.floor(rand() * LEVELS.length))];
}

/** Lower-case, letters/digits only — to compare topics and diagnoses. */
export function norm(s: string): string {
  return s.toLowerCase().normalize("NFKD").replace(/[^a-z0-9]+/g, " ").trim();
}

/** Pick a differential at random, avoiding the ones this player had recently for the same symptom. */
export function pickDifferential(options: string[], recent: string[], rand: () => number = Math.random): string[] {
  const seen = new Set<string>();
  const uniq = options.map((o) => o.trim()).filter((o) => {
    const k = norm(o);
    if (!k || seen.has(k)) return false;
    seen.add(k);
    return true;
  });
  const recentSet = new Set(recent.map(norm));
  const fresh = uniq.filter((o) => !recentSet.has(norm(o)));
  const pool = fresh.length ? fresh : uniq;
  // Shuffled order: the first is the pick, the rest are fall-backs if the library lacks it.
  const out = [...pool];
  for (let i = out.length - 1; i > 0; i--) {
    const j = Math.floor(rand() * (i + 1));
    [out[i], out[j]] = [out[j], out[i]];
  }
  return out;
}

// ---- Evidence ----------------------------------------------------------------

export interface EvidencePassage {
  id: string;
  domains?: string[];
  source_family?: string;
  text: string;
  pages?: { pdf_pages?: number[]; printed_pages?: string[] };
  source?: { source_name?: string | null; edition?: string | null; publication_year?: number | null;
             chapter?: string | null; section?: string | null };
}
export interface EvidenceResult {
  topic: string;
  model?: string;
  domains: { key: string; coverage: string; passage_ids: string[] }[];
  passages: EvidencePassage[];
  sources?: { source_name?: string | null; edition?: string | null; publication_year?: number | null; passage_count?: number }[];
  missing_evidence?: unknown[];
  conflicts?: unknown[];
  usage?: { requests?: number; input_tokens?: number; output_tokens?: number };
}

/** Enough library evidence to write a faithful case: passages for the presentation
 *  and for investigations or management, across at least four of the seven areas. */
export function evidenceIsSufficient(ev: EvidenceResult): boolean {
  if (!ev || !Array.isArray(ev.passages) || ev.passages.length < 5) return false;
  const covered = new Set((ev.domains ?? []).filter((d) => d.coverage && d.coverage !== "none").map((d) => d.key));
  if (!covered.has("clinical_presentation")) return false;
  if (!covered.has("management") && !covered.has("investigations")) return false;
  return covered.size >= 4;
}

/** The passages as the case writer / reviewer reads them, within a character budget. */
export function evidenceText(ev: EvidenceResult, maxChars = 60_000): string {
  const out: string[] = [];
  let used = 0;
  for (const p of ev.passages) {
    const s = p.source ?? {};
    const where = [s.source_name, s.edition, s.chapter, s.section].filter(Boolean).join(" · ");
    const pages = p.pages?.printed_pages?.length ? ` (p. ${p.pages.printed_pages.join(", ")})` : "";
    const block = `[${p.id}] ${p.source_family ?? "source"} — ${where}${pages}\n${p.text.trim()}`;
    if (used + block.length > maxChars) break;
    out.push(block);
    used += block.length + 2;
  }
  return out.join("\n\n");
}

/** Short, human list of the sources used (kept on the case for the investigation engine). */
export function sourceList(ev: EvidenceResult): string {
  return (ev.sources ?? []).filter((s) => s.source_name)
    .map((s) => [s.source_name, s.edition, s.publication_year].filter(Boolean).join(", "))
    .slice(0, 12).join("; ");
}

// ---- The generated case --------------------------------------------------------

export const AVATARS = Array.from({ length: 11 }, (_, i) => `case-img-${i + 1}`);

export function parseLoose(text: string): Record<string, unknown> {
  const t = text.trim().replace(/^```(?:json)?/i, "").replace(/```$/i, "").trim();
  try { return JSON.parse(t); } catch { /* fall through */ }
  const start = t.indexOf("{");
  const end = t.lastIndexOf("}");
  if (start >= 0 && end > start) return JSON.parse(t.slice(start, end + 1));
  throw new Error("model did not return JSON");
}

type Obj = Record<string, unknown>;
const obj = (v: unknown): Obj => (v && typeof v === "object" && !Array.isArray(v) ? v as Obj : {});
const strs = (v: unknown): string[] => Array.isArray(v) ? v.map((x) => String(x ?? "").trim()).filter(Boolean) : [];

/** Server-managed fields, the player's settings, and safe defaults. */
export function normalizeCase(raw: Obj, opts: {
  jobId: string; level: Level; minutes: number; specialty?: string;
  rand?: () => number;
}): Obj {
  const rand = opts.rand ?? Math.random;
  const c: Obj = { ...raw };
  c.slug = `USR_${opts.jobId.replace(/-/g, "").slice(0, 16).toUpperCase()}`;
  c.title = typeof c.title === "string" && c.title.trim() ? c.title.trim().slice(0, 80) : "A New Patient";
  c.difficulty = LEVEL_LABEL[opts.level];
  c.est_minutes = opts.minutes;
  c.is_published = false;

  const intro = obj(c.intro);
  const patient = obj(intro.patient);
  if (typeof patient.avatar !== "string" || !AVATARS.includes(patient.avatar)) {
    patient.avatar = AVATARS[Math.floor(rand() * AVATARS.length)];
  }
  const sex = String(patient.sex ?? "").toLowerCase();
  patient.sex = sex.startsWith("f") ? "female" : "male";
  const age = Number(patient.age);
  patient.age = Number.isFinite(age) && age >= 0 ? Math.round(age) : 40;
  intro.patient = patient;
  const personality = obj(intro.personality);
  personality.language = "english";
  intro.personality = personality;
  const sp = String(intro.specialty ?? opts.specialty ?? "").trim();
  const known = SPECIALTIES.find((s) => s.toLowerCase() === sp.toLowerCase());
  intro.specialty = known ?? (sp || "General Medicine");
  intro.countdown_minutes = opts.minutes;
  intro.user_made = true;
  delete intro.guidelines;                     // links only, and user cases have none
  const menus = obj(intro.menus);
  for (const k of ["exam", "investigations", "diagnosis", "treatment"]) menus[k] = strs(menus[k]);
  intro.menus = menus;
  c.intro = intro;

  c.truth = obj(c.truth);
  c.rubric = obj(c.rubric);
  for (const k of ["source_check", "insufficient", "source_notes", "slug_hint"]) delete c[k];
  return c;
}

/** Same checks as the admin case writer, plus the cross-references the engine relies on. */
export function validateCase(c: Obj): string[] {
  const problems: string[] = [];
  const intro = obj(c.intro), truth = obj(c.truth), rubric = obj(c.rubric);
  const menus = obj(intro.menus);
  if (!Object.keys(intro).length) problems.push("missing intro");
  if (!Object.keys(truth).length) problems.push("missing truth");
  if (!Object.keys(rubric).length) problems.push("missing rubric");
  if (!obj(intro.patient).name) problems.push("missing patient name");
  if (!String(intro.chief_complaint ?? "").trim()) problems.push("missing chief_complaint");
  const dx = String(truth.diagnosis ?? "").trim();
  if (!dx) problems.push("missing correct diagnosis");
  if (!Object.keys(obj(truth.physical_exam)).length) problems.push("missing physical_exam");
  if (!Object.keys(obj(truth.investigations)).length) problems.push("missing investigations");
  if (!Object.keys(obj(truth.vital_signs)).length) problems.push("missing vital_signs");
  const dxMenu = strs(menus.diagnosis);
  if (dx && dxMenu.length && !dxMenu.some((d) => norm(d) === norm(dx))) problems.push("diagnosis menu lacks the correct diagnosis");
  if (strs(menus.treatment).length < 2) problems.push("treatment menu too short");
  if (!strs(menus.investigations).length) problems.push("no investigations menu");
  return problems;
}

/** The diagnosis menu must contain the exact correct diagnosis (the engine matches on it). */
export function ensureDiagnosisInMenu(c: Obj): void {
  const intro = obj(c.intro), truth = obj(c.truth), menus = obj(intro.menus);
  const dx = String(truth.diagnosis ?? "").trim();
  const list = strs(menus.diagnosis);
  if (dx && !list.some((d) => norm(d) === norm(dx))) {
    list.unshift(dx);
    menus.diagnosis = list.slice(0, 5);
    intro.menus = menus;
    c.intro = intro;
  }
}

/** Words of the diagnosis that would give it away in a title (ignores filler words). */
const FILLER = new Set(["acute", "chronic", "with", "without", "and", "the", "of", "in", "due", "to", "syndrome",
  "disease", "disorder", "primary", "secondary", "type", "left", "right", "severe", "mild", "early", "late", "onset"]);

export function titleLeaksDiagnosis(title: string, diagnosis: string): boolean {
  const t = ` ${norm(title)} `;
  const d = norm(diagnosis);
  if (!d) return false;
  if (t.includes(` ${d} `)) return true;
  const words = d.split(" ").filter((w) => w.length >= 5 && !FILLER.has(w));
  return words.some((w) => t.includes(` ${w} `) || t.includes(` ${w.slice(0, 6)}`));
}

/** A neutral presentation title from the chief complaint (used when the model's title names the diagnosis). */
export function fallbackTitle(chief: string): string {
  const words = chief.replace(/["“”.]/g, "").split(/\s+/).filter(Boolean).slice(0, 5);
  const t = words.join(" ");
  return t ? t.charAt(0).toUpperCase() + t.slice(1) : "A New Patient";
}

// ---- Applying reviewer corrections ----------------------------------------------

export interface Correction { field_path: string; current_text: string; corrected_text: string; priority?: string }

/** Walk a dotted path ("truth.history.onset", "intro.menus.treatment.2"). */
function getParent(root: Obj, path: string): { parent: Obj | unknown[]; key: string | number } | null {
  const parts = path.split(".").filter(Boolean);
  if (!parts.length) return null;
  let cur: unknown = root;
  for (let i = 0; i < parts.length - 1; i++) {
    const p = parts[i];
    if (Array.isArray(cur)) cur = cur[Number(p)];
    else if (cur && typeof cur === "object") cur = (cur as Obj)[p];
    else return null;
  }
  const last = parts[parts.length - 1];
  if (Array.isArray(cur)) return { parent: cur, key: Number(last) };
  if (cur && typeof cur === "object") return { parent: cur as Obj, key: last };
  return null;
}

/** Apply must-fix / should-fix text corrections whose current text is really there.
 *  A corrected treatment option is renamed everywhere it is referenced (rubric). */
export function applyCorrections(c: Obj, corrections: Correction[]): number {
  let applied = 0;
  for (const fix of corrections) {
    if (fix.priority && !["must_fix", "should_fix"].includes(fix.priority)) continue;
    if (!fix.current_text || !fix.corrected_text || fix.current_text === fix.corrected_text) continue;
    const loc = getParent(c, fix.field_path);
    if (!loc) continue;
    const parent = loc.parent as Record<string | number, unknown>;
    const value = parent[loc.key];
    if (typeof value !== "string" || !value.includes(fix.current_text)) continue;
    const next = value.split(fix.current_text).join(fix.corrected_text);
    parent[loc.key] = next;
    applied++;
    // Keep menu strings and rubric strings identical (the scorer matches verbatim).
    if (/^intro\.menus\.(treatment|investigations|diagnosis|exam)\.\d+$/.test(fix.field_path)) {
      renameEverywhere(c.rubric, value, next);
      if (fix.field_path.includes(".diagnosis.")) {
        const truth = obj(c.truth);
        if (truth.diagnosis === value) truth.diagnosis = next;
      }
    }
  }
  return applied;
}

function renameEverywhere(node: unknown, from: string, to: string): void {
  if (Array.isArray(node)) {
    for (let i = 0; i < node.length; i++) {
      if (node[i] === from) node[i] = to;
      else renameEverywhere(node[i], from, to);
    }
  } else if (node && typeof node === "object") {
    for (const k of Object.keys(node as Obj)) {
      const v = (node as Obj)[k];
      if (v === from) (node as Obj)[k] = to;
      else renameEverywhere(v, from, to);
    }
  }
}

/** Friendly messages for the codes the app shows. */
export const ERRORS: Record<string, string> = {
  not_enough_info: "There isn't enough information on this topic. Please upload a guideline PDF.",
  pdf_not_covering: "Your PDF doesn't cover this topic well enough to build a case. Try another PDF or topic.",
  pdf_too_long: `That PDF has more than ${MAX_PDF_PAGES} pages. Please upload one with ${MAX_PDF_PAGES} pages or fewer.`,
  pdf_unreadable: "That PDF couldn't be read. Please try another file.",
  pdf_too_big: "That PDF is too large. Please upload one under 15 MB.",
  library_unavailable: "Curion's library isn't available right now. Please try again later, or upload a guideline PDF.",
  generation_failed: "Dr. Vix couldn't finish this one. Please try again — you haven't been charged.",
  safety_failed: "Dr. Vix couldn't make this case clinically safe. Please try again — you haven't been charged.",
  stopped: "This case stopped before it was finished. Please try again — you haven't been charged.",
};
