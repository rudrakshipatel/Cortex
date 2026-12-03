// =============================================================================
// Cortex — AI Clinical Tutor
//
// A virtual senior doctor who teaches the student. Higher-value / lower-volume,
// so it runs on the Model Router role `clinical_tutor` (Claude Sonnet 5 by
// default, swappable for GPT-5) with reasoning/teaching quality prioritised over
// cost. It is NOT called after every message — only on explicit triggers
// (`TUTOR_TRIGGERS` / `shouldCallTutor`). It teaches with Socratic questioning
// during the case and gives a full structured debrief afterwards.
//
// Source of truth is the Patient State: the tutor is grounded on the decision
// pathway + deterministically-computed "missed" items, and must not invent facts.
// =============================================================================

import type { SimulationEngine } from "../engine.ts";
import type { PatientState } from "../patient_state.ts";
import type { CaseTruth } from "../deterministic.ts";
import { buildDecisionPathway } from "./pathway.ts";
import type { ClinicalReasoningAssessment } from "./clinical_reasoning_agent.ts";
import type { BiasAnalysis } from "./bias_agent.ts";

// ---- When the tutor may be called -----------------------------------------

export type TutorTrigger =
  | "student_asked_for_help"
  | "student_stuck"
  | "major_reasoning_error"
  | "hint_requested"
  | "teaching_checkpoint"
  | "simulation_end";

export const TUTOR_TRIGGERS: readonly TutorTrigger[] = [
  "student_asked_for_help", "student_stuck", "major_reasoning_error",
  "hint_requested", "teaching_checkpoint", "simulation_end",
];

/** The tutor is expensive and should be used sparingly — only on a real trigger,
 *  never on every student message. The Orchestrator calls this to decide. */
export function shouldCallTutor(trigger: unknown): trigger is TutorTrigger {
  return typeof trigger === "string" && (TUTOR_TRIGGERS as readonly string[]).includes(trigger);
}

/** The canonical Socratic prompts the tutor draws from (it asks, rarely answers). */
export const SOCRATIC_BANK = [
  "What are your top differential diagnoses right now?",
  "What is the most dangerous diagnosis you must exclude?",
  "What key information are you still missing?",
  "What finding would change your leading diagnosis?",
  "Why did you choose this investigation?",
  "What would you do next, and why?",
];

// ---- Outputs ---------------------------------------------------------------

export interface TutorGuidance {
  message: string;                 // the tutor's spoken guidance (Socratic in tone)
  socraticQuestions: string[];     // the guiding questions posed this turn
  hintLevel: "nudge" | "guided" | "direct";
  gaveDirectAnswer: boolean;       // normally false — the tutor guides, not tells
}

export interface TutorDebrief {
  strengths: string[];
  // Where the student went WRONG and what they SHOULD HAVE DONE, each grouped by
  // clinical category (history/examination/investigations/diagnosis/management/
  // communication/patientSafety) so the debrief reads in a structured way.
  mistakesByCategory: Record<string, string[]>;
  missedByCategory: Record<string, string[]>;
  cognitiveBiases: string[];
  keyLearningPoints: string[];
  idealManagement: string[];       // model answer: how to ideally manage THIS case
  narrative: string;               // warm senior-doctor summary
}

// ---- Deterministic "missed" items (grounding, so the tutor invents nothing)

export interface DeterministicMissed {
  missedHistoryDomains: string[];
  missedExamFindings: { system: string; finding: string }[];
}

export function computeMissed(state: PatientState, truth: CaseTruth): DeterministicMissed {
  const revealed = new Set(state.examFindings.map((f) => `${f.system}|${f.finding}`));
  const missedExamFindings: { system: string; finding: string }[] = [];
  for (const [system, findings] of Object.entries(truth.examBySystem)) {
    for (const f of findings) {
      if (!revealed.has(`${system}|${f.finding}`)) missedExamFindings.push({ system, finding: f.finding });
    }
  }
  const asked = state.student.questions.map((q) => q.text.toLowerCase()).join(" | ");
  const missedHistoryDomains = Object.keys(truth.history).filter(
    (k) => !asked.includes(k.toLowerCase().replace(/_/g, " ")),
  );
  return { missedHistoryDomains, missedExamFindings };
}

// ---- Agent -----------------------------------------------------------------

export interface TutorGuidanceInput {
  trigger: TutorTrigger;
  studentMessage?: string;
  /** Case-correct next steps the student hasn't done yet (from rubric + state),
   *  so Dr. Vix can answer "what should I do next?" concretely for THIS case. */
  remaining?: Record<string, unknown>;
  reasoning?: ClinicalReasoningAssessment;
  bias?: BiasAnalysis;
}

export interface TutorDebriefInput {
  reasoning?: ClinicalReasoningAssessment;
  bias?: BiasAnalysis;
}

export class ClinicalTutorAgent {
  constructor(private readonly engine: SimulationEngine) {}

  /** In-case Socratic guidance. Escalates the hint level only as needed and
   *  almost never gives the answer outright. */
  async guide(input: TutorGuidanceInput): Promise<TutorGuidance> {
    const state = this.engine.getState() as PatientState;
    const pathway = buildDecisionPathway(state);
    const context = {
      trigger: input.trigger,
      studentMessage: input.studentMessage ?? null,
      currentSituation: { status: state.meta.status, timeElapsedMin: state.timeElapsedMin, vitals: state.vitals, disease: { severity: state.disease.severity, trajectory: state.disease.trajectory } },
      pathway,
      remaining: input.remaining ?? null,
      reasoning: input.reasoning ?? null,
      bias: input.bias ?? null,
      socraticBank: SOCRATIC_BANK,
    };
    const res = await this.engine.invokeModel("clinical_tutor", {
      system: GUIDE_SYSTEM_PROMPT,
      messages: [{ role: "user", content: JSON.stringify(context) }],
      json: true,
    });
    return parseGuidance(res.json, input.trigger);
  }

  /** Post-case debrief across the nine required sections. */
  async debrief(input: TutorDebriefInput): Promise<TutorDebrief> {
    const state = this.engine.getState() as PatientState;
    const pathway = buildDecisionPathway(state);
    const truth = this.engine.getCaseTruth() as CaseTruth;
    const missed = computeMissed(state, truth);
    // The correct diagnosis + presenting picture + the case's available tests ground
    // the "idealManagement" model answer so it's specific to THIS patient.
    const context = {
      pathway, reasoning: input.reasoning, bias: input.bias, deterministicMissed: missed,
      correctDiagnosis: truth.correctDiagnosis,
      presentingComplaint: state.presentingComplaint,
      availableInvestigations: Object.values(truth.investigations).map((r) => r.name || r.key),
    };
    const res = await this.engine.invokeModel("clinical_tutor", {
      system: DEBRIEF_SYSTEM_PROMPT,
      messages: [{ role: "user", content: JSON.stringify(context) }],
      json: true,
      maxTokens: 2000,
    });
    return parseDebrief(res.json, missed);
  }
}

// ---- Prompts ---------------------------------------------------------------

const GROUNDING = `Use ONLY the facts present in the provided Patient State / pathway. Never invent a clinical finding, result, vital sign or number. If something wasn't established in the encounter, treat it as unknown.`;

const GUIDE_SYSTEM_PROMPT = [
  `You are Dr. Vix, the friendly senior mentor doctor in this training app, helping a medical student during a live case. Speak in the first person as "I" (you are Dr. Vix). Use simple, clear, basic English.`,
  `If the student asks you something (studentMessage — e.g. "what should I do next?", "what am I missing?", "which test should I order?"), answer THAT question directly and usefully as their mentor. Give a concrete, actionable steer for next-step questions (name the kind of action — e.g. "secure IV access and give a fluid bolus", "check a bedside glucose") without doing the thinking they should do.`,
  `You are given "remaining": for THIS case, what the student has NOT done yet — historyTaken / examined / investigationsOrdered / treatmentStarted flags, plus missingKeyHistory, missingIndicatedExams, missingIndicatedInvestigations, and appropriateManagement. When the student asks what to do next or seems stuck, use "remaining" to give a CONCRETE, case-correct steer: name the specific history area, examination, or test to do next, steering to the EARLIEST incomplete stage (history → examination → investigations → management). For example, if they have not examined yet, tell them to examine and name the most relevant system (e.g. "start with a general and neurological examination"). Pick only the one or two most important next steps — do not list everything. Do NOT name a specific drug/treatment or reveal the diagnosis unless the student is clearly at the management stage or explicitly asks how to treat.`,
  GROUNDING,
  `Teach with SOCRATIC QUESTIONING where it helps: end your reply with AT MOST ONE guiding question, woven naturally into the message. Make it specific to this moment; do NOT fall back on the same generic questions each turn, and never repeat a question you have already asked. Keep the "socraticQuestions" array empty (the question lives in your message).`,
  `Escalate hint level as needed: "nudge" (mostly a question), "guided" (a directed pointer + what to focus on), "direct" (a brief, concrete next step — use when they clearly ask what to do or are stuck after nudges). Do NOT hand them the final diagnosis outright unless they have essentially reached it themselves.`,
  `Keep it short, warm and conversational — a sentence or two plus your questions.`,
  `Reply with ONLY: {"message":string,"socraticQuestions":string[],"hintLevel":"nudge"|"guided"|"direct","gaveDirectAnswer":boolean}`,
].join("\n");

const DEBRIEF_SYSTEM_PROMPT = [
  `You are Dr. Vix, the friendly senior mentor doctor in this training app, giving a medical student their post-case debrief. Speak warmly in the first person as "I", in simple, clear, basic English. Be specific, kind and actionable — say clearly what they did well, where they went wrong, and what to do differently next time.`,
  GROUNDING,
  `You are given: the full decision pathway, the clinical reasoning assessment, the cognitive bias analysis, deterministically-computed missed items (missed history domains + missed examination findings), the CORRECT diagnosis for the case, the presenting complaint, and the investigations available in this case — use the missed lists as the factual basis for the "missed" sections; phrase them helpfully, do not add invented ones.`,
  `Do not penalise the student merely for a diagnosis that differs from the final answer — credit defensible reasoning.`,
  `Produce: "strengths", "cognitiveBiases", "keyLearningPoints", "idealManagement" (each an array of short concrete points), plus two GROUPED objects "mistakesByCategory" and "missedByCategory", and a "narrative".`,
  `"mistakesByCategory" = where the student went WRONG; "missedByCategory" = what the student SHOULD HAVE DONE but didn't. Each is a JSON OBJECT keyed by clinical category — use ONLY these keys: "history", "examination", "investigations", "diagnosis", "management", "communication", "patientSafety". Each value is an array of short, concrete points for that category. INCLUDE ONLY categories that actually have points — omit empty ones entirely. Put reasoning/diagnostic errors under "diagnosis", history-question gaps under "history", missed tests under "investigations", treatment/escalation errors under "management", and safety/red-flag issues under "patientSafety". Ground these in what the student actually did (the missed history domains + missed exam findings provided are the factual basis for the history/examination entries).`,
  `"idealManagement" is the MODEL ANSWER for how to ideally manage THIS patient given the correct diagnosis (correctDiagnosis) — NOT what the student did. Give a comprehensive, correctly-ORDERED plan: FIRST the key investigations that should be considered (name the tests), THEN the medications and/or emergency protocols needed to manage this patient correctly (name the drugs with route/urgency where relevant, and any time-critical emergency steps), reflecting standard clinical guidelines for this condition. This is the only section where you SHOULD state best-practice management even if the student never did it — the GROUNDING rule (no inventing patient results) still applies to the other sections, but here you describe standard correct care for the known diagnosis. 5–8 concise, clinical points.`,
  `Also a short warm "narrative" summary that is SPECIFIC TO WHAT THIS STUDENT ACTUALLY DID — reference their real actions and omissions from the pathway (e.g. which tests they ordered, whether they took a history or examined, what they got right or wrong). Do NOT write a generic intro like "you saw a patient with X, let's talk through it" — go straight to how they handled it. 2–4 sentences.`,
  `Reply with ONLY a JSON object: {"strengths":[],"mistakesByCategory":{},"missedByCategory":{},"cognitiveBiases":[],"keyLearningPoints":[],"idealManagement":[],"narrative":""}.`,
].join("\n");

// ---- Parsing ---------------------------------------------------------------

function parseGuidance(json: unknown, _trigger: TutorTrigger): TutorGuidance {
  const o = (json ?? {}) as Record<string, unknown>;
  const level = String(o.hintLevel);
  return {
    message: typeof o.message === "string" ? o.message : "",
    socraticQuestions: strArray(o.socraticQuestions),
    hintLevel: (["nudge", "guided", "direct"] as const).includes(level as "nudge") ? (level as TutorGuidance["hintLevel"]) : "nudge",
    gaveDirectAnswer: o.gaveDirectAnswer === true,
  };
}

/** Parse a {category: string[]} object, keeping only non-empty string arrays. */
function objOfArrays(x: unknown): Record<string, string[]> {
  const out: Record<string, string[]> = {};
  if (x && typeof x === "object") {
    for (const [k, v] of Object.entries(x as Record<string, unknown>)) {
      const arr = strArray(v);
      if (arr.length) out[k] = arr;
    }
  }
  return out;
}

function parseDebrief(json: unknown, missed: DeterministicMissed): TutorDebrief {
  const o = (json ?? {}) as Record<string, unknown>;
  const missedByCategory = objOfArrays(o.missedByCategory);
  // Ground the history/examination entries in the deterministically-computed misses
  // if the model left them out, so those categories are never silently empty.
  if (!missedByCategory.history?.length && missed.missedHistoryDomains.length) {
    missedByCategory.history = missed.missedHistoryDomains.map((d) => d.replace(/_/g, " "));
  }
  if (!missedByCategory.examination?.length && missed.missedExamFindings.length) {
    missedByCategory.examination = missed.missedExamFindings.map((f) => `${f.system}: ${f.finding}`);
  }
  return {
    strengths: strArray(o.strengths),
    mistakesByCategory: objOfArrays(o.mistakesByCategory),
    missedByCategory,
    cognitiveBiases: strArray(o.cognitiveBiases),
    keyLearningPoints: strArray(o.keyLearningPoints),
    idealManagement: strArray(o.idealManagement),
    narrative: typeof o.narrative === "string" ? o.narrative : "",
  };
}

function strArray(x: unknown): string[] {
  return Array.isArray(x) ? x.filter((v): v is string => typeof v === "string") : [];
}
