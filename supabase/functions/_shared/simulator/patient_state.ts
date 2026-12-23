// =============================================================================
// Cortex Simulation Engine — Patient State
//
// THE SINGLE SOURCE OF TRUTH for one simulated encounter. Every agent reads from
// this object; no agent keeps its own copy of patient information. Deterministic
// systems (exam, investigations, physiology, pharmacology) write here; LLM
// agents may only PROPOSE changes, which the engine validates before committing
// (see engine.ts). An LLM output is never allowed to contradict this state.
//
// Pure data + pure helpers only — no I/O, no model calls, no remote imports —
// so it type-checks and unit-tests in isolation.
// =============================================================================

import type { SimEvent } from "./events.ts";

export const PATIENT_STATE_SCHEMA_VERSION = 1;

export type Sex = "male" | "female" | "other" | "unknown";
export type Severity = "none" | "mild" | "moderate" | "severe" | "critical";
export type Likelihood = "high" | "moderate" | "low" | "excluded";

/** How a physical-examination finding is elicited. */
export type ExamTechnique =
  | "inspection" | "palpation" | "percussion" | "auscultation" | "special" | "general";

/** Investigation families the module supports. */
export type InvestigationCategory =
  | "bloods" | "urine" | "ecg" | "xray" | "ultrasound" | "ct" | "mri" | "micro" | "other";
export type EncounterStatus =
  | "intro" | "history" | "examination" | "investigations"
  | "diagnosis" | "treatment" | "debrief" | "ended";

// ---- Sub-structures --------------------------------------------------------

export interface Demographics {
  name: string;
  age: number;
  sex: Sex;
  occupation?: string;
  ethnicity?: string;
  weightKg?: number;
  heightCm?: number;
}

/** How the patient communicates. `emotionalState` is mutable during the encounter;
 *  the rest is stable so the Patient Agent stays in character. */
export interface PatientPersona {
  personality?: string;                       // free-form, e.g. "anxious but cooperative"
  anxiety?: "low" | "moderate" | "high";
  cooperation?: "low" | "medium" | "high";
  talkativeness?: "low" | "medium" | "high";
  healthLiteracy?: "low" | "average" | "high";
  language?: string;
  emotionalState?: string;                    // current emotion, updated as the case evolves
}

/** A single vitals reading, tagged with the sim-clock minute it was taken. */
export interface VitalSigns {
  hr?: number;        // beats/min
  sbp?: number;       // systolic mmHg
  dbp?: number;       // diastolic mmHg
  rr?: number;        // breaths/min
  spo2?: number;      // % on stated support
  tempC?: number;     // °C
  gcs?: number;       // 3–15
  bmi?: number;
  painScore?: number; // 0–10
  capturedAtMin?: number;
}

export interface Symptom {
  name: string;
  present: boolean;
  severity?: Severity;
  onsetMin?: number;      // sim-time the symptom began (may be < 0, i.e. before arrival)
  notes?: string;
}

/** History fact keyed by domain: pmh | meds | allergies | family | social | systems | hpc … */
export interface HistoryItem {
  domain: string;
  text: string;
}

export interface ExamFinding {
  system: string;          // e.g. "Cardiovascular"
  technique?: ExamTechnique; // inspection | palpation | percussion | auscultation | special | general
  maneuver?: string;       // free-text label, e.g. "Apex beat"
  finding: string;
  abnormal?: boolean;
  revealedAtMin?: number;
}

export interface InvestigationResult {
  key: string;             // stable id, e.g. "ecg"
  name: string;            // display, e.g. "12-lead ECG"
  category?: InvestigationCategory | string;
  result: string | Record<string, unknown>;
  abnormal?: boolean;
  critical?: boolean;
  turnaroundMin?: number;  // predefined lab/imaging turnaround
  available?: boolean;     // false = not offered for this case
  orderedAtMin?: number;   // when the student ordered it
  resultedAtMin?: number;  // when the result becomes available
  // ---- Investigation Result Engine (LLM-inferred) extras -------------------
  // Present when the result was produced by the Investigation Result Engine
  // (inferred from the case scenario + guidelines) rather than authored.
  summary?: string;                 // one-line result summary
  details?: string[];               // concise bullet findings
  clinicalRelevance?: string;       // not_relevant | relevant | highly_relevant
  status?: string;                  // normal | abnormal | pending | not_applicable
  confidence?: string;              // low | medium | high
  imageRequired?: boolean;          // true → an illustrative image should be rendered
  imageGenerationPrompt?: string;   // structured prompt for the image-generation service
  inferred?: boolean;               // true → produced by the engine, not authored
  imageUrl?: string;                // the case's stored picture of this result (made in Curion Admin)
  imageType?: string;               // ecg | xray | ct | mri | ultrasound | … (with imageUrl)
}

export interface Differential {
  name: string;
  likelihood?: Likelihood;
  source: "case" | "student" | "model";
}

export interface Medication {
  name: string;
  drugClass?: string;
  dose?: string;
  route?: string;
  frequency?: string;
  startedAtMin?: number;
  stoppedAtMin?: number;
}

export interface Allergy {
  substance: string;
  reaction?: string;
  severity?: Severity;
}

export interface Contraindication {
  drugOrClass: string;
  reason: string;          // e.g. "eGFR 22", "documented anaphylaxis"
}

/** Ground-truth disease model driving progression + deterministic physiology. */
export interface DiseaseModel {
  id: string;
  name: string;
  severity: Severity;
  stage: string;                 // free-form clinical stage, e.g. "evolving STEMI"
  progressionRatePerMin?: number; // abstract 0..1 deterioration/min without treatment
  trajectory: "improving" | "stable" | "worsening";
}

/** Clinical truth the patient will NOT volunteer; the engine reads it to resolve
 *  deterministic queries but never ships it wholesale to a conversation model. */
export interface HiddenClinicalInfo {
  correctDiagnosis: string;
  occultFindings: ExamFinding[];
  latentResults: InvestigationResult[];
  redFlags: string[];
  notes?: string;
}

// ---- Student activity (also mirrored into eventHistory) --------------------

export interface StudentQuestion { atMin: number; text: string; intent?: string }
export interface StudentExamination { atMin: number; system: string; maneuver?: string }
export interface StudentInvestigation { atMin: number; key: string; indicated?: boolean }
export interface StudentDecision {
  atMin: number;
  kind: "differential" | "diagnosis" | "treatment" | "referral" | "escalation" | "disposition";
  value: string;
  correct?: boolean;
}

/** A referral the student makes to one or more specialty teams, with an optional
 *  free-text referral note. One action may name several specialties at once. */
export interface StudentReferral {
  atMin: number;
  specialties: string[];
  note?: string;
}

/** A transfer of a critical patient to a higher-care unit — the ALTERNATIVE to
 *  discharge (a case ends with one or the other, never both). Carries the chosen
 *  destination unit and the ISBAR/handover note (reason, workup, critical status,
 *  pre-assumed diagnosis, advice). Both are mandatory in the UI. */
export interface StudentTransfer {
  atMin: number;
  destination: string;
  handover: string;        // ISBAR free text
}
export interface StudentError {
  atMin: number;
  category: "safety" | "omission" | "commission" | "sequencing" | "communication";
  detail: string;
  harmful?: boolean;
}

// ---- The Patient State -----------------------------------------------------

export interface PatientState {
  schemaVersion: number;
  encounterId: string;
  caseId: string;

  demographics: Demographics;
  persona: PatientPersona;
  presentingComplaint: string;
  history: HistoryItem[];
  symptoms: Symptom[];
  hidden: HiddenClinicalInfo;

  vitals: VitalSigns;                 // current
  vitalsHistory: VitalSigns[];        // trend

  examFindings: ExamFinding[];        // findings the student has revealed
  investigationResults: InvestigationResult[]; // results the student has resulted

  differentials: Differential[];
  confirmedDiagnosis?: string;
  disease: DiseaseModel;

  medications: Medication[];
  referrals: StudentReferral[];       // specialty referrals the student has made
  transfer?: StudentTransfer;         // terminal disposition: transfer to a higher-care unit
  allergies: Allergy[];
  contraindications: Contraindication[];
  complications: string[];            // ids of complications the physiology engine has triggered

  timeElapsedMin: number;

  student: {
    questions: StudentQuestion[];
    examinations: StudentExamination[];
    investigations: StudentInvestigation[];
    decisions: StudentDecision[];
    errors: StudentError[];
  };

  eventHistory: SimEvent[];

  meta: {
    status: EncounterStatus;
    createdAtMin: number;
    updatedAtMin: number;
  };
}

// ---- Factory + helpers -----------------------------------------------------

export interface NewPatientStateInput {
  encounterId: string;
  caseId: string;
  demographics: Demographics;
  persona?: PatientPersona;
  presentingComplaint: string;
  disease: DiseaseModel;
  history?: HistoryItem[];
  symptoms?: Symptom[];
  vitals?: VitalSigns;
  allergies?: Allergy[];
  contraindications?: Contraindication[];
  differentials?: Differential[];
  hidden: HiddenClinicalInfo;
}

export function createPatientState(input: NewPatientStateInput): PatientState {
  return {
    schemaVersion: PATIENT_STATE_SCHEMA_VERSION,
    encounterId: input.encounterId,
    caseId: input.caseId,
    demographics: input.demographics,
    persona: input.persona ?? {},
    presentingComplaint: input.presentingComplaint,
    history: input.history ?? [],
    symptoms: input.symptoms ?? [],
    hidden: input.hidden,
    vitals: { ...(input.vitals ?? {}), capturedAtMin: 0 },
    vitalsHistory: input.vitals ? [{ ...input.vitals, capturedAtMin: 0 }] : [],
    examFindings: [],
    investigationResults: [],
    differentials: input.differentials ?? [],
    confirmedDiagnosis: undefined,
    disease: input.disease,
    medications: [],
    referrals: [],
    allergies: input.allergies ?? [],
    contraindications: input.contraindications ?? [],
    complications: [],
    timeElapsedMin: 0,
    student: { questions: [], examinations: [], investigations: [], decisions: [], errors: [] },
    eventHistory: [],
    meta: { status: "intro", createdAtMin: 0, updatedAtMin: 0 },
  };
}

/** A view of the state SAFE to hand a conversation model — never includes
 *  `hidden`, correct diagnosis, latent results or the rubric. */
export type SafePatientView = Omit<PatientState, "hidden" | "eventHistory">;

export function toSafeView(s: PatientState): SafePatientView {
  const { hidden: _hidden, eventHistory: _events, ...rest } = s;
  return rest;
}

/** Deep-ish clone so callers can never mutate the committed state in place. */
export function clonePatientState(s: PatientState): PatientState {
  return JSON.parse(JSON.stringify(s)) as PatientState;
}
