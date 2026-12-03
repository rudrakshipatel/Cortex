// =============================================================================
// Cortex — Case rubric: types + adapter
//
// The authored per-case rubric (which history questions / exams / investigations /
// treatments matter, the correct diagnosis, etc.) and the adapter that builds it
// from a stored `simulator_cases.rubric` row. The criterion-level scoring that
// CONSUMES this rubric lives in rubric_criteria.ts + agents/assessment_agent.ts.
// =============================================================================

import type { FiveCategory } from "./rubric_criteria.ts";

/** How much a criterion matters. Missing an essential item costs far more than
 *  omitting an optional one. Defaults to "important" when a case doesn't specify. */
export type CriterionTier = "essential" | "important" | "optional";

export interface RubricItem {
  id: string;
  label: string;
  matches?: string[];   // keywords/keys/names that count as "done"
  domain?: string;      // history domain
  system?: string;      // exam system
  key?: string;         // investigation key
  tier?: CriterionTier; // essential | important | optional (default important)
}

export interface CaseRubric {
  /** Optional per-case override of the five overall category weights (else the
   *  defaults in rubric_criteria.ts apply). */
  categoryWeights?: Partial<Record<FiveCategory, number>>;
  criticalQuestions?: RubricItem[];
  indicatedExams?: RubricItem[];
  indicatedInvestigations?: RubricItem[];
  unnecessaryInvestigations?: string[];
  criticalActions?: RubricItem[];
  dangerousTreatments?: string[];
  appropriateManagement?: string[];
  /** Specialty teams it is appropriate to refer this patient to (ground truth for
   *  scoring the management plan / disposition — never shown to the student). */
  appropriateReferrals?: string[];
  /** Higher-care unit(s) it is appropriate to TRANSFER this (critical) patient to —
   *  ground truth for scoring the transfer disposition; never shown to the student. */
  appropriateTransfer?: string[];
  correctDiagnosis?: string;
  acceptableDiagnoses?: string[];
  timeTargetMin?: number;
}

/** Build a CaseRubric from a stored `simulator_cases.rubric` row. */
export function caseRubricFromStored(raw: Record<string, unknown>, correctDiagnosis: string): CaseRubric {
  const history = (raw.history as { required?: string[] }) ?? {};
  const exam = (raw.exam as { indicated?: string[] }) ?? {};
  const inv = (raw.investigations as { indicated?: string[]; critical?: string[]; unnecessary?: string[] }) ?? {};
  const tx = (raw.treatment as { appropriate?: string[]; harmful?: string[] }) ?? {};
  const ref = (raw.referral as { appropriate?: string[] }) ?? (raw.referrals as { appropriate?: string[] }) ?? {};
  const trf = (raw.transfer as { appropriate?: string[] }) ?? (raw.disposition as { transfer?: string[] } | undefined ?? {});

  return {
    // Tiers: a case's `investigations.critical` are the time-critical must-dos →
    // essential; the rest default to "important" (missing them matters, but less
    // than an essential).
    criticalQuestions: (history.required ?? []).map((d) => ({ id: d, label: d.replace(/_/g, " "), domain: d, tier: "important" as const })),
    indicatedExams: (exam.indicated ?? []).map((s) => ({ id: s, label: s, system: s, tier: "important" as const })),
    indicatedInvestigations: (inv.indicated ?? []).map((k) => ({ id: k, label: k, key: k, tier: "important" as const })),
    unnecessaryInvestigations: inv.unnecessary ?? [],
    criticalActions: (inv.critical ?? []).map((k) => ({ id: k, label: k, key: k, matches: [k], tier: "essential" as const })),
    dangerousTreatments: tx.harmful ?? [],
    appropriateManagement: tx.appropriate ?? [],
    appropriateReferrals: ref.appropriate ?? [],
    appropriateTransfer: (trf as { appropriate?: string[]; transfer?: string[] }).appropriate
      ?? (trf as { transfer?: string[] }).transfer ?? [],
    correctDiagnosis,
    acceptableDiagnoses: (raw.acceptableDiagnoses as string[]) ?? [],
    timeTargetMin: typeof raw.timeTargetMin === "number" ? raw.timeTargetMin : undefined,
  };
}
