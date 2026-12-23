// =============================================================================
// Cortex Simulation Engine — Deterministic Clinical Systems
//
// Examination findings, investigation results, physiology (vitals progression,
// deterioration, recovery, complications) and pharmacology (drug validation +
// effects) are resolved by CODE reading the case's authored ground truth + the
// Patient State — NEVER by an LLM. Exam/investigation delegate to clinical.ts,
// physiology to physiology.ts, pharmacology to pharmacology.ts. This is what
// guarantees the sim is reproducible and no model can invent or contradict a fact.
// =============================================================================

import type { ClinicalScore } from "./scores.ts";
import type { EcgPattern } from "./ecg.ts";
import type {
  PatientState, VitalSigns, ExamFinding, InvestigationResult, Medication, ExamTechnique,
} from "./patient_state.ts";
import { resolveExamFindings, lookupInvestigation, type InvestigationLookup } from "./clinical.ts";
import {
  PhysiologyEngine, type PhysiologyConfig, type PhysiologyStepResult,
} from "./physiology.ts";
import {
  PharmacologyEngine, activeTreatmentEffects,
  type MedicationEvaluation, type MedicationOrder, type TreatmentEffect,
} from "./pharmacology.ts";

/** Authored ground truth for one case (persisted in simulator_cases.truth). */
export interface CaseTruth {
  history: Record<string, string>;                 // domain/key → the patient's honest answer
  examBySystem: Record<string, ExamFinding[]>;     // system → findings revealed on exam
  investigations: Record<string, InvestigationResult>; // key → result
  physiology: PhysiologyConfig;
  pharmacology: {
    rules: PharmRule[];                             // legacy simple rules (still honoured)
    contraindications?: Record<string, string[]>;  // drugId → extra contraindication flags for this case
    effects?: Record<string, TreatmentEffect>;     // drugId → case-specific effect override
    targetDiseaseId?: string;                       // disease id curative drugs must match
  };
  correctDiagnosis: string;
  /** Generalised bedside scores the case states (GCS, APGAR, …) — shown on the
   *  live monitor. Observable data, never diagnosis-specific scores. */
  clinicalScores?: ClinicalScore[];
  /** How the live monitor should draw this patient's lead II. */
  ecg?: EcgPattern;
}

/** @deprecated kept as an alias — physiology config now lives in physiology.ts. */
export type PhysiologyTruth = PhysiologyConfig;

/** Legacy simple pharmacology rule (superseded by the medication database, but
 *  still applied for cases authored against it). */
export interface PharmRule {
  match: { drug?: string; drugClass?: string };
  effect: "curative" | "supportive" | "harmful" | "neutral";
  trajectory?: "improving" | "stable" | "worsening";
  contraindicatedIf?: { allergyTo?: string; contraindication?: string };
  note?: string;
}

export interface PharmOutcome {
  effect: PharmRule["effect"];
  trajectory?: PharmRule["trajectory"];
  contraindicated: boolean;
  harmful: boolean;
  note?: string;
}

/** The contract every deterministic clinical system implements. */
export interface DeterministicSystems {
  resolveExam(state: PatientState, truth: CaseTruth, system: string, technique?: ExamTechnique, maneuver?: string): ExamFinding[];
  resolveInvestigation(state: PatientState, truth: CaseTruth, key: string): InvestigationLookup;
  /** Advance physiology deterministically (vitals + complications). */
  physiologyStep(state: PatientState, truth: CaseTruth, minutes: number): PhysiologyStepResult;
  /** Vitals-only convenience over physiologyStep (backward compatible). */
  physiologyTick(state: PatientState, truth: CaseTruth, minutes: number): VitalSigns;
  /** Full deterministic drug evaluation (validation → effect). */
  evaluateMedication(state: PatientState, truth: CaseTruth, order: MedicationOrder): MedicationEvaluation;
  /** Simple outcome for a structured Medication (backward compatible). */
  pharmacology(state: PatientState, truth: CaseTruth, med: Medication): PharmOutcome;
}

// ---- Default, case-driven implementation ----------------------------------

export class CaseDrivenSystems implements DeterministicSystems {
  private readonly pharm = new PharmacologyEngine();

  resolveExam(_state: PatientState, truth: CaseTruth, system: string, technique?: ExamTechnique, maneuver?: string): ExamFinding[] {
    return resolveExamFindings(truth, system, technique, maneuver);
  }

  resolveInvestigation(_state: PatientState, truth: CaseTruth, key: string): InvestigationLookup {
    return lookupInvestigation(truth, key);
  }

  physiologyStep(state: PatientState, truth: CaseTruth, minutes: number): PhysiologyStepResult {
    const engine = new PhysiologyEngine(truth.physiology);
    return engine.step({
      vitals: state.vitals,
      timeElapsedMin: state.timeElapsedMin,
      severity: state.disease.severity,
      trajectory: state.disease.trajectory,
      minutes,
      activeEffects: activeTreatmentEffects(state, truth, state.timeElapsedMin + minutes),
      triggeredComplicationIds: state.complications,
    });
  }

  physiologyTick(state: PatientState, truth: CaseTruth, minutes: number): VitalSigns {
    return this.physiologyStep(state, truth, minutes).vitals;
  }

  evaluateMedication(state: PatientState, truth: CaseTruth, order: MedicationOrder): MedicationEvaluation {
    return this.pharm.evaluate(state, truth, order);
  }

  /** Backward-compatible simple path: evaluate a structured Medication and also
   *  honour any legacy PharmRule authored on the case. */
  pharmacology(state: PatientState, truth: CaseTruth, med: Medication): PharmOutcome {
    const legacy = truth.pharmacology.rules.find((r) =>
      (r.match.drug && eq(r.match.drug, med.name)) ||
      (r.match.drugClass && med.drugClass && eq(r.match.drugClass, med.drugClass)));
    if (legacy) {
      const contraByAllergy = !!legacy.contraindicatedIf?.allergyTo &&
        state.allergies.some((a) => eq(a.substance, legacy.contraindicatedIf!.allergyTo!));
      const contraByFlag = !!legacy.contraindicatedIf?.contraindication &&
        state.contraindications.some((c) => eq(c.drugOrClass, legacy.contraindicatedIf!.contraindication!));
      const contraindicated = contraByAllergy || contraByFlag;
      return { effect: legacy.effect, trajectory: legacy.trajectory, contraindicated, harmful: legacy.effect === "harmful" || contraindicated, note: legacy.note };
    }
    const evalResult = this.pharm.evaluate(state, truth, { rawDrug: med.name, drugId: med.name, doseValue: undefined, route: med.route as MedicationOrder["route"], freeText: med.name });
    return {
      effect: evalResult.effect.kind === "symptomatic" ? "supportive" : evalResult.effect.kind,
      trajectory: evalResult.effect.trajectory,
      contraindicated: evalResult.contraindications.length > 0 || evalResult.allergyConflicts.length > 0,
      harmful: evalResult.harmful,
      note: evalResult.effect.note,
    };
  }
}

function eq(a: string, b: string): boolean {
  return a.trim().toLowerCase() === b.trim().toLowerCase();
}
