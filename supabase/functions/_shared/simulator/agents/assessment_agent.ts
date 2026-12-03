// =============================================================================
// Cortex — Criterion-level assessment agent
//
// Produces a 0–4 achievement level for every rubric criterion (rubric_criteria.ts):
//   • OBJECTIVE criteria (diagnosis correctness, differentials, investigation
//     selection, treatment, essential stabilization, red-flag questioning) are
//     leveled DETERMINISTICALLY from the case ground truth + what the student did.
//   • QUALITATIVE criteria (empathy, structure, safety-netting, explanation, …) are
//     leveled by the evaluation model from the real conversation + a factual brief.
// It also detects critical safety failures for the score cap. Best-effort: if the
// model is unavailable, objective criteria still score and qualitative ones are
// flagged "insufficient" (excluded), so a scorecard is always produced.
// =============================================================================

import type { SimulationEngine } from "../engine.ts";
import type { PatientState } from "../patient_state.ts";
import type { CaseRubric, RubricItem } from "../scoring.ts";
import { RUBRIC_CRITERIA, type Achievement, type FiveCategory } from "../rubric_criteria.ts";

/** Interleave the student's questions and the patient's replies into a readable
 *  transcript, in time order (Doctor = student, Patient = simulated patient). */
function buildConversation(state: PatientState): { speaker: string; text: string }[] {
  const lines: { atMin: number; speaker: string; text: string }[] = [];
  for (const q of state.student.questions) {
    const text = (q.text ?? "").trim();
    if (text) lines.push({ atMin: q.atMin ?? 0, speaker: "Doctor", text });
  }
  for (const e of state.eventHistory) {
    if (e.type !== "patient.utterance") continue;
    const text = String((e.data as { text?: string } | undefined)?.text ?? "").trim();
    if (text) lines.push({ atMin: e.atMin ?? 0, speaker: "Patient", text });
  }
  return lines.sort((a, b) => a.atMin - b.atMin);
}

export interface CriticalSafety { dangerous: string[]; missedEssential: string[] }
export interface AssessmentResult {
  levels: Record<string, Achievement>;
  categoryFeedback: Record<FiveCategory, { strengths: string[]; issues: string[]; recommendations: string[]; significance: string }>;
  critical: CriticalSafety;
}

// ---- deterministic helpers -------------------------------------------------
const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9 ]+/g, " ").replace(/\s+/g, " ").trim();
const STOP = new Set(["acute", "chronic", "left", "right", "of", "the", "and", "with", "syndrome", "disease", "disorder"]);
function dxMatch(a: string, b: string): boolean { const x = norm(a), y = norm(b); return !!x && !!y && (x === y || x.includes(y) || y.includes(x)); }
function sharesKeyword(a: string, b: string): boolean {
  const t = (s: string) => new Set(norm(s).split(" ").filter((w) => w.length > 3 && !STOP.has(w)));
  const ta = t(a), tb = t(b); for (const w of ta) if (tb.has(w)) return true; return false;
}
/** 0–4 from a coverage fraction. */
function levelFromFrac(f: number): Achievement { return f >= 0.9 ? 4 : f >= 0.7 ? 3 : f >= 0.45 ? 2 : f > 0 ? 1 : 0; }

function domainAsked(it: RubricItem, elicited: Set<string>, questions: string[]): boolean {
  const domain = (it.domain ?? it.id).toLowerCase();
  if (elicited.has(domain)) return true;
  const keys = [domain.replace(/_/g, " "), ...(it.matches ?? []).map((m) => m.toLowerCase())];
  return questions.some((q) => keys.some((k) => k.length > 2 && q.includes(k)));
}
function matched(needle: string, pool: string[]): boolean {
  const n = needle.toLowerCase();
  return pool.some((g) => g.includes(n) || n.includes(g));
}

/** Levels for the objective criteria, plus the critical-safety flags. */
export function deterministicLevels(state: PatientState, rubric: CaseRubric): { levels: Record<string, Achievement>; critical: CriticalSafety } {
  const elicited = new Set(state.history.map((h) => h.domain.toLowerCase()));
  const questions = state.student.questions.map((q) => q.text.toLowerCase());
  const orderedKeys = new Set(state.student.investigations.map((i) => i.key.toLowerCase()));
  const givenMeds = state.medications.map((m) => m.name.toLowerCase());
  const attempted = state.eventHistory.filter((e) => e.type === "student.treatment").map((e) => {
    const d = e.data as Record<string, unknown>; const o = d.order as Record<string, unknown> | undefined;
    return String(d.drug ?? o?.rawDrug ?? "").toLowerCase();
  }).filter(Boolean);
  const pool = [...new Set([...givenMeds, ...attempted])];
  const dx = (state.confirmedDiagnosis ?? "").trim();

  const levels: Record<string, Achievement> = {};

  // d_primary — correctness with partial credit.
  if (!dx) levels.d_primary = 0;
  else if (rubric.correctDiagnosis && dxMatch(dx, rubric.correctDiagnosis)) levels.d_primary = 4;
  else if ((rubric.acceptableDiagnoses ?? []).some((a) => dxMatch(dx, a))) levels.d_primary = 3;
  else if (rubric.correctDiagnosis && sharesKeyword(dx, rubric.correctDiagnosis)) levels.d_primary = 2;
  else levels.d_primary = 1;

  // d_differentials — did the correct dx appear among the differentials?
  const ddx = state.differentials.map((d) => d.name);
  if (rubric.correctDiagnosis && ddx.some((n) => dxMatch(n, rubric.correctDiagnosis!))) levels.d_differentials = 4;
  else if ((rubric.acceptableDiagnoses ?? []).some((a) => ddx.some((n) => dxMatch(n, a)))) levels.d_differentials = 3;
  else if (ddx.length >= 2) levels.d_differentials = 2;
  else if (ddx.length === 1) levels.d_differentials = 1;
  else levels.d_differentials = 0;

  // m_investigations — indicated coverage minus over-investigation.
  const indicated = rubric.indicatedInvestigations ?? [];
  if (indicated.length === 0) levels.m_investigations = "insufficient";
  else {
    const done = indicated.filter((it) => orderedKeys.has((it.key ?? it.label).toLowerCase())).length;
    const unnecessary = (rubric.unnecessaryInvestigations ?? []).filter((k) => orderedKeys.has(k.toLowerCase())).length;
    let lvl = levelFromFrac(done / indicated.length) as number;
    lvl = Math.max(0, lvl - Math.min(2, unnecessary));
    levels.m_investigations = lvl as Achievement;
  }

  // m_treatment — appropriate coverage, harmful penalised.
  const apps = rubric.appropriateManagement ?? [];
  const dangerous = (rubric.dangerousTreatments ?? []).filter((d) => matched(d, pool));
  if (apps.length === 0 && pool.length === 0 && dangerous.length === 0) levels.m_treatment = "insufficient";
  else {
    const appr = apps.filter((a) => matched(a, pool)).length;
    let lvl: number;
    if (apps.length === 0) lvl = 4;                               // nothing specific required → judged on harm only
    else if (appr === 0) lvl = pool.length ? 1 : 0;
    else lvl = Math.max(2, levelFromFrac(appr / apps.length) as number);
    lvl = Math.max(0, lvl - dangerous.length * 2);               // harmful treatment drops it hard
    levels.m_treatment = lvl as Achievement;
  }

  // s_stabilize — essential critical actions performed.
  const criticals = rubric.criticalActions ?? [];
  if (criticals.length === 0) levels.s_stabilize = "na";          // nothing time-critical in this case
  else {
    const done = criticals.filter((it) => {
      const needles = [it.key, it.label, ...(it.matches ?? [])].filter(Boolean).map((s) => String(s).toLowerCase());
      return needles.some((n) => orderedKeys.has(n) || pool.some((g) => g.includes(n) || n.includes(g)));
    }).length;
    levels.s_stabilize = levelFromFrac(done / criticals.length);
  }

  // h_redflags — coverage of the case's essential/red-flag questions.
  const critQ = rubric.criticalQuestions ?? [];
  if (critQ.length === 0) levels.h_redflags = "insufficient";
  else levels.h_redflags = levelFromFrac(critQ.filter((it) => domainAsked(it, elicited, questions)).length / critQ.length);

  // critical safety: harmful treatment given, or an essential critical action missed.
  const missedEssential = criticals
    .filter((it) => {
      const needles = [it.key, it.label, ...(it.matches ?? [])].filter(Boolean).map((s) => String(s).toLowerCase());
      return !needles.some((n) => orderedKeys.has(n) || pool.some((g) => g.includes(n) || n.includes(g)));
    })
    .map((it) => it.label);
  return { levels, critical: { dangerous, missedEssential } };
}

const QUALITATIVE = Object.values(RUBRIC_CRITERIA).flat().filter((c) => c.kind === "qualitative");

function perfBrief(state: PatientState, rubric: CaseRubric): string {
  const q = state.student.questions.map((x) => x.text).filter(Boolean);
  const exams = state.examFindings.map((f) => f.system);
  const inv = state.investigationResults.map((r) => `${r.name}${r.abnormal || r.critical ? " (abnormal)" : ""}`);
  const meds = state.medications.map((m) => m.name);
  const referrals = (state.referrals ?? []).map((r) =>
    r.note && r.note.trim() ? `${r.specialties.join(", ")} (note: ${r.note.trim()})` : r.specialties.join(", "),
  );
  const lines = [
    `Correct diagnosis (hidden from student): ${rubric.correctDiagnosis ?? "—"}`,
    `Student's diagnosis: ${state.confirmedDiagnosis || "none submitted"}`,
    `Differentials given: ${state.differentials.map((d) => d.name).join(", ") || "none"}`,
    `Questions the student asked: ${q.join(" | ") || "none"}`,
    `Examinations performed: ${exams.join(", ") || "none"}`,
    `Investigations + results: ${inv.join(", ") || "none"}`,
    `Treatments given: ${meds.join(", ") || "none"}`,
    `Referrals the student made: ${referrals.join("; ") || "none"}`,
    `Case appropriate referrals (ground truth): ${(rubric.appropriateReferrals ?? []).join(", ") || "—"}`,
    `Case red-flag / essential questions: ${(rubric.criticalQuestions ?? []).map((c) => c.label).join(", ") || "—"}`,
  ];
  // Disposition: the student either DISCHARGED or TRANSFERRED (mutually exclusive).
  // When a transfer happened, hand the evaluator the destination, the ISBAR handover
  // and the appropriate unit(s), plus explicit scoring guidance so the disposition
  // criteria (m_plan, s_disposition) weigh the unit choice and the handover.
  if (state.transfer) {
    lines.push(
      `DISPOSITION — TRANSFER (patient was transferred, NOT discharged):`,
      `  • Destination unit chosen: ${state.transfer.destination}`,
      `  • Case appropriate transfer unit(s) (ground truth): ${(rubric.appropriateTransfer ?? []).join(", ") || "—"}`,
      `  • ISBAR / handover the student wrote: ${state.transfer.handover || "(blank)"}`,
      `  When scoring m_plan (management plan / disposition) and s_disposition (safe disposition), judge this transfer on: (1) whether the DESTINATION UNIT is appropriate for this critical patient; (2) the QUALITY of the ISBAR handover — give specific weight to the stated PRE-ASSUMED DIAGNOSIS and the ADVICE/recommendation for ongoing management, alongside the reason, workup and critical status. A correct unit with a clear, complete ISBAR scores high; a wrong unit, or a vague/missing diagnosis or advice, scores low.`,
    );
  }
  return lines.join("\n");
}

export class AssessmentAgent {
  constructor(private readonly engine: SimulationEngine) {}

  async assess(rubric: CaseRubric): Promise<AssessmentResult> {
    const state = this.engine.getState() as PatientState;
    const { levels: objective, critical } = deterministicLevels(state, rubric);
    const conversation = buildConversation(state).map((l) => `${l.speaker}: ${l.text}`).join("\n");

    const emptyFeedback = () => ({ strengths: [], issues: [], recommendations: [], significance: "" });
    const categoryFeedback = {
      historyTaking: emptyFeedback(), communication: emptyFeedback(), patientSafety: emptyFeedback(),
      management: emptyFeedback(), diagnosis: emptyFeedback(),
    } as AssessmentResult["categoryFeedback"];

    let qualitative: Record<string, Achievement> = {};
    try {
      const res = await this.engine.invokeModel("evaluation", {
        system: SYSTEM_PROMPT,
        messages: [{ role: "user", content: `PERFORMANCE BRIEF\n${perfBrief(state, rubric)}\n\nCONVERSATION\n${conversation || "(no conversation captured)"}` }],
        json: true,
        maxTokens: 1800,
      });
      const o = (res.json ?? {}) as Record<string, unknown>;
      qualitative = parseLevels(o.levels);
      mergeFeedback(categoryFeedback, o.feedback);
    } catch (_e) {
      // Model unavailable → objective criteria still score; qualitative stay "insufficient".
    }

    // Objective levels always win (they are ground-truth); qualitative fill the rest.
    const levels: Record<string, Achievement> = {};
    for (const c of QUALITATIVE) levels[c.id] = qualitative[c.id] ?? "insufficient";
    Object.assign(levels, objective);
    return { levels, categoryFeedback, critical };
  }
}

function parseLevels(v: unknown): Record<string, Achievement> {
  const out: Record<string, Achievement> = {};
  if (v && typeof v === "object") {
    for (const [k, raw] of Object.entries(v as Record<string, unknown>)) {
      if (raw === "na") out[k] = "na";
      else if (raw === "insufficient") out[k] = "insufficient";
      else {
        const n = typeof raw === "number" ? raw : Number(raw);
        if (Number.isFinite(n) && n >= 0 && n <= 4) out[k] = Math.round(n) as Achievement;
      }
    }
  }
  return out;
}
function mergeFeedback(into: AssessmentResult["categoryFeedback"], v: unknown): void {
  if (!v || typeof v !== "object") return;
  const arr = (x: unknown) => Array.isArray(x) ? x.filter((s): s is string => typeof s === "string" && !!s.trim()) : [];
  for (const [cat, fb] of Object.entries(v as Record<string, unknown>)) {
    if (!(cat in into) || !fb || typeof fb !== "object") continue;
    const f = fb as Record<string, unknown>;
    (into as Record<string, { strengths: string[]; issues: string[]; recommendations: string[]; significance: string }>)[cat] = {
      strengths: arr(f.strengths), issues: arr(f.issues), recommendations: arr(f.recommendations),
      significance: typeof f.significance === "string" ? f.significance : "",
    };
  }
}

const SYSTEM_PROMPT = [
  `You are a clinical examiner scoring a medical student's simulated encounter against a fixed rubric.`,
  `You are given a factual PERFORMANCE BRIEF (what the student actually did — treat as ground truth) and the full CONVERSATION (student = "Doctor", simulated patient = "Patient").`,
  `Assign an ACHIEVEMENT LEVEL to each QUALITATIVE criterion below, from the student's actual performance:`,
  `  4 = Excellent (fully meets it) · 3 = Good (minor omissions) · 2 = Partial (important omissions) · 1 = Poor (major deficiencies) · 0 = Not demonstrated (no evidence).`,
  `Use "na" ONLY when the criterion is genuinely irrelevant to THIS case (not because the student skipped it — that is a low level).`,
  `Use "insufficient" when the encounter simply provides no evidence to judge it (e.g. the student never reached that stage) — never invent a score.`,
  `Judge each criterion ONLY on its own competency. Asking many questions is NOT automatically good communication. Do not reward actions that were not performed, and do not penalise a reasonable alternative approach.`,
  `Criteria (id: what it means):`,
  ...QUALITATIVE.map((c) => `  ${c.id}: ${c.label}`),
  `Also give brief per-category feedback grounded ONLY in the brief/conversation — never fabricated.`,
  `Reply with ONLY: {"levels":{"<id>":0-4|"na"|"insufficient", ...for every id above},"feedback":{"historyTaking":{"strengths":string[],"issues":string[],"recommendations":string[],"significance":string}, ...one per category: communication, patientSafety, management, diagnosis}}`,
].join("\n");
