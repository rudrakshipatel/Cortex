// =============================================================================
// Cortex — Criterion-level clinical assessment rubric
//
// Five categories, each scored from weighted sub-criteria on a 0–4 achievement
// scale (points = weight × level/4). Category score = Σ points over the criteria
// that were assessed, normalised by their weight (so not-applicable / unassessable
// criteria are excluded proportionately — never silently scored 0). The overall is
// the configurable weighted sum of the five category scores.
//
// The MODEL decides each criterion's achievement level from the real encounter;
// CODE here does every piece of arithmetic, so the numbers are transparent and
// reproducible from the levels. See assessment_agent.ts for how levels are set.
// =============================================================================

export type FiveCategory = "historyTaking" | "communication" | "patientSafety" | "management" | "diagnosis";
export const FIVE_CATEGORIES: FiveCategory[] = ["historyTaking", "communication", "patientSafety", "management", "diagnosis"];

/** Overall weighting of the five categories (must sum to 1). Kept here so it can
 *  be tuned in one place, or overridden per-case via CaseRubric.categoryWeights. */
export const DEFAULT_CATEGORY_WEIGHTS: Record<FiveCategory, number> = {
  historyTaking: 0.20, communication: 0.15, patientSafety: 0.15, management: 0.35, diagnosis: 0.15,
};

/** A criterion's achievement: 0–4, "na" (genuinely not applicable to this case →
 *  excluded + normalised), or "insufficient" (not enough evidence to judge →
 *  excluded + flagged, never invented). "na"/"insufficient" are NOT a failing 0. */
export type Achievement = 0 | 1 | 2 | 3 | 4 | "na" | "insufficient";

export interface Criterion {
  id: string;
  label: string;
  weight: number;               // within its category; the category's weights sum to 100
  kind: "objective" | "qualitative"; // objective → can be grounded deterministically; qualitative → model judges the conversation
}

/** The rubric. Weights within each category sum to 100. */
export const RUBRIC_CRITERIA: Record<FiveCategory, Criterion[]> = {
  historyTaking: [
    { id: "h_structure", label: "Structure and logical flow of history", weight: 15, kind: "qualitative" },
    { id: "h_presenting", label: "Presenting complaint and symptom characterization", weight: 20, kind: "qualitative" },
    { id: "h_associated", label: "Relevant associated symptoms", weight: 20, kind: "qualitative" },
    { id: "h_findings", label: "Relevant positive and negative findings", weight: 15, kind: "qualitative" },
    { id: "h_background", label: "Past medical, medication, allergy and social history", weight: 15, kind: "qualitative" },
    { id: "h_redflags", label: "Red flags and essential case-specific questions", weight: 15, kind: "objective" },
  ],
  communication: [
    { id: "c_empathy", label: "Empathy and acknowledgment of patient concerns", weight: 20, kind: "qualitative" },
    { id: "c_explain", label: "Clear, understandable explanations", weight: 20, kind: "qualitative" },
    { id: "c_listening", label: "Active listening and appropriate questioning", weight: 20, kind: "qualitative" },
    { id: "c_respect", label: "Respect, professionalism and patient-centered behaviour", weight: 15, kind: "qualitative" },
    { id: "c_rapport", label: "Rapport and appropriate conversational flow", weight: 15, kind: "qualitative" },
    { id: "c_nextsteps", label: "Explaining next steps and checking understanding", weight: 10, kind: "qualitative" },
  ],
  patientSafety: [
    { id: "s_urgency", label: "Recognition of urgency and time-critical conditions", weight: 25, kind: "qualitative" },
    { id: "s_stabilize", label: "Timely initiation of essential stabilization or treatment", weight: 20, kind: "objective" },
    { id: "s_redflags", label: "Recognition and communication of relevant red flags", weight: 15, kind: "qualitative" },
    { id: "s_safetynet", label: "Safety-netting and when to seek urgent care", weight: 15, kind: "qualitative" },
    { id: "s_monitor", label: "Appropriate monitoring, reassessment and escalation", weight: 15, kind: "qualitative" },
    { id: "s_disposition", label: "Safe discharge, follow-up and disposition", weight: 10, kind: "qualitative" },
  ],
  management: [
    { id: "m_investigations", label: "Selection of appropriate investigations", weight: 20, kind: "objective" },
    { id: "m_interpretation", label: "Interpretation and use of investigation results", weight: 15, kind: "qualitative" },
    { id: "m_treatment", label: "Correct and appropriate treatment", weight: 25, kind: "objective" },
    { id: "m_medsafety", label: "Medication safety, contraindications and dosing", weight: 15, kind: "qualitative" },
    { id: "m_monitor", label: "Monitoring and reassessment of treatment response", weight: 10, kind: "qualitative" },
    { id: "m_plan", label: "Management plan, referral, admission or discharge", weight: 15, kind: "qualitative" },
  ],
  diagnosis: [
    { id: "d_primary", label: "Correct primary diagnosis", weight: 50, kind: "objective" },
    { id: "d_specificity", label: "Appropriate diagnostic specificity", weight: 15, kind: "qualitative" },
    { id: "d_support", label: "Use of history, findings and investigations to support the diagnosis", weight: 20, kind: "qualitative" },
    { id: "d_differentials", label: "Recognition of important differential diagnoses", weight: 15, kind: "objective" },
  ],
};

export interface ScoredCriterion {
  id: string;
  label: string;
  weight: number;
  achievement: Achievement;
  points: number | null;   // weight × level/4, or null when na/insufficient
}
export interface ScoredCategory {
  score: number;           // 0–100, or -1 when nothing could be assessed
  criteria: ScoredCriterion[];
  assessedWeight: number;  // sum of weights that counted (for transparency)
}
export interface CriterionScorecard {
  overall: number;         // 0–100 weighted sum of assessed categories
  categories: Record<FiveCategory, ScoredCategory>;
  categoryWeights: Record<FiveCategory, number>;
}

const isLevel = (a: Achievement): a is 0 | 1 | 2 | 3 | 4 => typeof a === "number";

/** Score one category from its criterion achievements. Normalises over the
 *  criteria that were actually assessed (na/insufficient excluded). */
function scoreCategory(criteria: Criterion[], levels: Record<string, Achievement>): ScoredCategory {
  const scored: ScoredCriterion[] = [];
  let got = 0, assessedWeight = 0;
  for (const c of criteria) {
    const a = levels[c.id] ?? "insufficient";
    if (isLevel(a)) {
      const points = Math.round((c.weight * (a / 4)) * 100) / 100;
      got += c.weight * (a / 4);
      assessedWeight += c.weight;
      scored.push({ id: c.id, label: c.label, weight: c.weight, achievement: a, points });
    } else {
      scored.push({ id: c.id, label: c.label, weight: c.weight, achievement: a, points: null });
    }
  }
  const score = assessedWeight > 0 ? Math.round((got / assessedWeight) * 100) : -1;
  return { score, criteria: scored, assessedWeight };
}

/** Compute the full five-category scorecard from per-criterion achievements.
 *  `weights` overrides the default category weights (kept configurable). */
export function scoreCriteria(
  levels: Record<string, Achievement>,
  weights: Partial<Record<FiveCategory, number>> = {},
): CriterionScorecard {
  const categoryWeights = { ...DEFAULT_CATEGORY_WEIGHTS, ...weights };
  const categories = {} as Record<FiveCategory, ScoredCategory>;
  let num = 0, den = 0;
  for (const cat of FIVE_CATEGORIES) {
    const sc = scoreCategory(RUBRIC_CRITERIA[cat], levels);
    categories[cat] = sc;
    if (sc.score >= 0) { num += sc.score * categoryWeights[cat]; den += categoryWeights[cat]; }
  }
  return { overall: den > 0 ? Math.round(num / den) : 0, categories, categoryWeights };
}

/** All criterion ids, flat — handy for prompting the model and validation. */
export const ALL_CRITERIA: Criterion[] = FIVE_CATEGORIES.flatMap((c) => RUBRIC_CRITERIA[c]);
