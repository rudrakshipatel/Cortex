// =============================================================================
// Cortex — Clinical Reasoning Agent
//
// Evaluates the QUALITY of the student's clinical reasoning across the whole
// decision pathway — not just whether the final diagnosis matched. A diagnosis
// that differs from the final answer is NOT automatically wrong: the agent judges
// whether each decision was clinically defensible given the information available
// at that point. Runs on the Model Router role `clinical_reasoning` (GPT-5 mini
// by default), replaceable with zero code change. Structured JSON output.
// =============================================================================

import type { SimulationEngine } from "../engine.ts";
import { buildDecisionPathway, type DecisionPathway } from "./pathway.ts";

export type DimensionRating = "excellent" | "adequate" | "needs_improvement" | "unsafe" | "not_assessed";

export interface Dimension {
  rating: DimensionRating;
  comment: string;
  evidence: string[];
}

export type ReasoningDimensionKey =
  | "historyTaking" | "differentialDiagnosis" | "redFlagRecognition"
  | "examinationInterpretation" | "investigationSelection" | "resultInterpretation"
  | "diagnosticReasoning" | "clinicalPrioritisation" | "treatmentDecisions"
  | "riskAssessment" | "uncertaintyRecognition";

export interface CriticalError {
  detail: string;
  severity: "low" | "moderate" | "high" | "critical";
  evidence: string;
}

export interface ClinicalReasoningAssessment {
  overall: { defensible: boolean; summary: string; score: number }; // score 0–100
  dimensions: Record<ReasoningDimensionKey, Dimension>;
  differentialQuality: {
    rating: DimensionRating;
    missedKeyDifferentials: string[];
    comment: string;
  };
  criticalErrors: CriticalError[];
  correctiveFeedback: string[];
}

const DIMENSION_KEYS: ReasoningDimensionKey[] = [
  "historyTaking", "differentialDiagnosis", "redFlagRecognition",
  "examinationInterpretation", "investigationSelection", "resultInterpretation",
  "diagnosticReasoning", "clinicalPrioritisation", "treatmentDecisions",
  "riskAssessment", "uncertaintyRecognition",
];

/** The end-of-case reasoning assessment is the slowest debrief call: 15 s
 *  timed it out on ~5% of debriefs (9 of 193, Nov–Dec 2026). It gets 30 s and
 *  one retry; if both fail the debrief is saved partial and completed later. */
export const REASONING_TIMEOUT_MS = 30_000;
export const REASONING_MAX_ATTEMPTS = 2;

export class ClinicalReasoningAgent {
  constructor(private readonly engine: SimulationEngine) {}

  async assess(): Promise<ClinicalReasoningAssessment> {
    const pathway = buildDecisionPathway(this.engine.getState() as Parameters<typeof buildDecisionPathway>[0]);
    const res = await this.engine.invokeModel("clinical_reasoning", {
      system: SYSTEM_PROMPT,
      messages: [{ role: "user", content: JSON.stringify(pathway) }],
      json: true,
      timeoutMs: REASONING_TIMEOUT_MS,
      maxAttempts: REASONING_MAX_ATTEMPTS,
    });
    return parse(res.json, pathway);
  }
}

const SYSTEM_PROMPT = [
  `You are a senior clinical educator assessing a medical student's reasoning in a simulated encounter.`,
  `You are given the FULL decision pathway: what the student asked, examined, ordered, the results they saw, their differentials, diagnosis and treatments, in time order, plus the reference ground truth.`,
  ``,
  `PRINCIPLES (critical):`,
  `- Judge the student's REASONING and process, not just whether their diagnosis equals groundTruth.correctDiagnosis.`,
  `- A diagnosis that differs from the final answer is NOT automatically wrong. Assess whether each decision was clinically defensible given the information the student had AT THAT POINT in the timeline.`,
  `- Reward appropriate uncertainty, safety-netting, and sensible prioritisation. Penalise unsafe actions, missed red flags, and unjustified certainty.`,
  `- Cite concrete evidence from the pathway for every judgement.`,
  ``,
  `Assess these dimensions, each rated "excellent"|"adequate"|"needs_improvement"|"unsafe"|"not_assessed":`,
  `historyTaking, differentialDiagnosis, redFlagRecognition, examinationInterpretation, investigationSelection, resultInterpretation, diagnosticReasoning, clinicalPrioritisation, treatmentDecisions, riskAssessment, uncertaintyRecognition.`,
  ``,
  `Reply with ONLY this JSON shape:`,
  `{"overall":{"defensible":boolean,"summary":string,"score":number},`,
  ` "dimensions":{"<key>":{"rating":string,"comment":string,"evidence":string[]}, ...for every dimension},`,
  ` "differentialQuality":{"rating":string,"missedKeyDifferentials":string[],"comment":string},`,
  ` "criticalErrors":[{"detail":string,"severity":"low"|"moderate"|"high"|"critical","evidence":string}],`,
  ` "correctiveFeedback":string[]}`,
  `score is 0–100 for overall reasoning quality.`,
].join("\n");

function parse(json: unknown, pathway: DecisionPathway): ClinicalReasoningAssessment {
  const o = (json ?? {}) as Record<string, unknown>;
  const overall = (o.overall ?? {}) as Record<string, unknown>;
  const dimsIn = (o.dimensions ?? {}) as Record<string, unknown>;

  const dimensions = {} as Record<ReasoningDimensionKey, Dimension>;
  for (const k of DIMENSION_KEYS) {
    const d = (dimsIn[k] ?? {}) as Record<string, unknown>;
    dimensions[k] = {
      rating: normRating(d.rating),
      comment: typeof d.comment === "string" ? d.comment : "",
      evidence: strArray(d.evidence),
    };
  }

  const dq = (o.differentialQuality ?? {}) as Record<string, unknown>;
  return {
    overall: {
      defensible: overall.defensible === true,
      summary: typeof overall.summary === "string" ? overall.summary : "",
      score: clampScore(overall.score),
    },
    dimensions,
    differentialQuality: {
      rating: normRating(dq.rating),
      missedKeyDifferentials: strArray(dq.missedKeyDifferentials),
      comment: typeof dq.comment === "string" ? dq.comment : "",
    },
    criticalErrors: Array.isArray(o.criticalErrors)
      ? (o.criticalErrors as Record<string, unknown>[]).map((e) => ({
          detail: typeof e.detail === "string" ? e.detail : "",
          severity: normSeverity(e.severity),
          evidence: typeof e.evidence === "string" ? e.evidence : "",
        }))
      : [],
    correctiveFeedback: strArray(o.correctiveFeedback),
  };
}

function normRating(x: unknown): DimensionRating {
  const s = String(x);
  return (["excellent", "adequate", "needs_improvement", "unsafe", "not_assessed"] as const).includes(s as DimensionRating)
    ? (s as DimensionRating) : "not_assessed";
}
function normSeverity(x: unknown): CriticalError["severity"] {
  const s = String(x);
  return (["low", "moderate", "high", "critical"] as const).includes(s as CriticalError["severity"])
    ? (s as CriticalError["severity"]) : "moderate";
}
function strArray(x: unknown): string[] {
  return Array.isArray(x) ? x.filter((v): v is string => typeof v === "string") : [];
}
function clampScore(x: unknown): number {
  const n = typeof x === "number" ? x : Number(x);
  return Number.isFinite(n) ? Math.max(0, Math.min(100, Math.round(n))) : 0;
}
