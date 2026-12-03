// =============================================================================
// Cortex — Evaluation & Scoring Engine
//
// Numbers first, prose second. `computeScorecard` (scoring.ts) produces ALL the
// numbers deterministically from the case rubric + Patient State + event history.
// The `evaluation` model (GPT-5 mini by default) then ONLY interprets that
// scorecard — plus the reasoning/bias analyses — into an educational debrief. It
// is never asked to decide a score.
//
// The final result is persisted (via an injected sink) so Cortex can track
// longitudinal weaknesses and personalise future cases.
// =============================================================================

import type { SimulationEngine } from "../engine.ts";
import type { PatientState } from "../patient_state.ts";
import type { CaseRubric } from "../scoring.ts";
import {
  scoreCriteria, FIVE_CATEGORIES, RUBRIC_CRITERIA, type FiveCategory, type CriterionScorecard,
} from "../rubric_criteria.ts";
import { AssessmentAgent, type AssessmentResult, type CriticalSafety } from "./assessment_agent.ts";
import type { ClinicalReasoningAssessment } from "./clinical_reasoning_agent.ts";
import type { BiasAnalysis } from "./bias_agent.ts";

/** Patient Safety is capped at this score whenever a critical safety failure
 *  (a dangerous treatment, or a missed essential/time-critical action) occurs, so
 *  one grave error is never hidden by a high average. */
const SAFETY_CAP = 40;

export interface EvaluationInput {
  rubric: CaseRubric;
  reasoning?: ClinicalReasoningAssessment;
  bias?: BiasAnalysis;
}

export interface EvaluationResult {
  overallScore: number;                                  // weighted sum of the five
  categoryScores: Record<string, number>;                // the five categories (-1 = not assessed)
  criticalErrors: string[];
  missedOpportunities: string[];
  strengths: string[];
  cognitiveBiases: string[];
  clinicalReasoningWeaknesses: string[];
  recommendedLearningAreas: string[];
  finalDebrief: string;
  scorecard: CriterionScorecard;                         // full criterion-level detail
}

/** What we persist for longitudinal analysis / personalisation. */
export interface PerformanceRecord {
  encounterId: string;
  caseId: string;
  overallScore: number;
  categoryScores: Record<string, number>;
  criticalErrors: string[];
  cognitiveBiases: string[];
  recommendedLearningAreas: string[];
  createdAtIso: string;
}

export class EvaluationEngine {
  constructor(
    private readonly engine: SimulationEngine,
    /** Optional sink to persist the performance record (e.g. SupabaseSimStore). */
    private readonly persist?: (rec: PerformanceRecord) => Promise<void>,
  ) {}

  async evaluate(input: EvaluationInput): Promise<EvaluationResult> {
    const state = this.engine.getState() as PatientState;

    // Criterion-level assessment: objective criteria scored from the case ground
    // truth, qualitative criteria by the evaluation model (best-effort, one pass).
    const assessment: AssessmentResult = await new AssessmentAgent(this.engine).assess(input.rubric);
    const scorecard = scoreCriteria(assessment.levels, input.rubric.categoryWeights);

    // Critical safety rule: a dangerous treatment or a missed essential/time-critical
    // action caps Patient Safety and is flagged explicitly — never hidden by a high
    // average. The overall is then recomputed from the capped category scores.
    const critical: CriticalSafety = assessment.critical;
    const criticalFlags: string[] = [
      ...critical.dangerous.map((d) => `Critical safety failure — dangerous/contraindicated treatment: ${d}`),
      ...critical.missedEssential.map((m) => `Critical safety failure — essential action not performed: ${m}`),
    ];
    if (criticalFlags.length && scorecard.categories.patientSafety.score > SAFETY_CAP) {
      scorecard.categories.patientSafety.score = SAFETY_CAP;
      recomputeOverall(scorecard);
    }

    const categoryScores: Record<string, number> = {};
    for (const c of FIVE_CATEGORIES) categoryScores[c] = scorecard.categories[c].score;

    // Feedback assembled from the per-category criterion feedback — grounded, never invented.
    const fb = assessment.categoryFeedback;
    const flat = (pick: (f: AssessmentResult["categoryFeedback"][FiveCategory]) => string[]) =>
      FIVE_CATEGORIES.flatMap((c) => pick(fb[c])).filter(Boolean);
    const result: EvaluationResult = {
      overallScore: scorecard.overall,
      categoryScores,
      criticalErrors: criticalFlags,
      missedOpportunities: flat((f) => f.issues),
      strengths: flat((f) => f.strengths),
      cognitiveBiases: (input.bias?.biases ?? []).map((b) => `${b.type}: ${b.evidence}`),
      clinicalReasoningWeaknesses: input.reasoning?.correctiveFeedback ?? flat((f) => f.issues),
      recommendedLearningAreas: flat((f) => f.recommendations),
      finalDebrief: composeDebrief(scorecard, fb),
      scorecard,
    };

    // Persist for longitudinal tracking.
    if (this.persist) {
      await this.persist({
        encounterId: state.encounterId,
        caseId: state.caseId,
        overallScore: result.overallScore,
        categoryScores,
        criticalErrors: result.criticalErrors,
        cognitiveBiases: result.cognitiveBiases,
        recommendedLearningAreas: result.recommendedLearningAreas,
        createdAtIso: new Date().toISOString(),
      });
    }
    return result;
  }
}

/** Recompute the weighted overall from the (possibly capped) category scores. */
function recomputeOverall(sc: CriterionScorecard): void {
  let num = 0, den = 0;
  for (const c of FIVE_CATEGORIES) {
    const s = sc.categories[c].score;
    if (s >= 0) { num += s * sc.categoryWeights[c]; den += sc.categoryWeights[c]; }
  }
  sc.overall = den > 0 ? Math.round(num / den) : 0;
}

const CAT_LABEL: Record<FiveCategory, string> = {
  historyTaking: "History taking", communication: "Communication", patientSafety: "Patient safety",
  management: "Management", diagnosis: "Diagnosis",
};
function composeDebrief(sc: CriterionScorecard, fb: AssessmentResult["categoryFeedback"]): string {
  const assessed = FIVE_CATEGORIES.filter((c) => sc.categories[c].score >= 0);
  if (!assessed.length) return "Not enough of the encounter was completed to assess performance reliably.";
  const best = assessed.reduce((a, b) => (sc.categories[b].score > sc.categories[a].score ? b : a));
  const worst = assessed.reduce((a, b) => (sc.categories[b].score < sc.categories[a].score ? b : a));
  const grade = sc.overall >= 75 ? "a strong performance" : sc.overall >= 60 ? "a competent performance"
    : sc.overall >= 40 ? "a developing performance" : "a difficult run";
  const sig = fb[worst]?.significance;
  return `Overall ${sc.overall}/100 — ${grade}. Strongest area: ${CAT_LABEL[best]} (${sc.categories[best].score}). Focus next on ${CAT_LABEL[worst]} (${sc.categories[worst].score})${sig ? ` — ${sig}` : ""}. See the category breakdown below.`;
}
