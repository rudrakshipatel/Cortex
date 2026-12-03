// =============================================================================
// Cortex — Cognitive Bias Agent
//
// Inspects the student's decision pathway for the classic diagnostic biases and
// investigation errors, citing concrete evidence from the timeline. Like the
// reasoning agent, it never marks a student wrong merely for a differing
// diagnosis — a bias is flagged only when the PROCESS shows it. Runs on the Model
// Router role `bias_analysis` (GPT-5 mini by default), replaceable freely.
// Structured JSON output.
// =============================================================================

import type { SimulationEngine } from "../engine.ts";
import { buildDecisionPathway, type DecisionPathway } from "./pathway.ts";

export type BiasType =
  | "anchoring" | "premature_closure" | "confirmation" | "availability"
  | "search_satisficing" | "framing" | "over_investigation" | "under_investigation";

export const BIAS_TYPES: BiasType[] = [
  "anchoring", "premature_closure", "confirmation", "availability",
  "search_satisficing", "framing", "over_investigation", "under_investigation",
];

export interface DetectedBias {
  type: BiasType;
  present: boolean;
  evidence: string;                       // concrete citation from the pathway
  severity: "low" | "moderate" | "high";
  correctiveFeedback: string;
}

export interface BiasAnalysis {
  summary: string;
  biases: DetectedBias[];                  // only those present
}

export class CognitiveBiasAgent {
  constructor(private readonly engine: SimulationEngine) {}

  async analyze(): Promise<BiasAnalysis> {
    const pathway = buildDecisionPathway(this.engine.getState() as Parameters<typeof buildDecisionPathway>[0]);
    const res = await this.engine.invokeModel("bias_analysis", {
      system: SYSTEM_PROMPT,
      messages: [{ role: "user", content: JSON.stringify(pathway) }],
      json: true,
    });
    return parse(res.json, pathway);
  }
}

const SYSTEM_PROMPT = [
  `You are a clinical educator analysing a medical student's decision pathway for COGNITIVE BIAS.`,
  `You are given the full timeline: questions, examinations, investigations + results, differentials, diagnosis and treatments, plus reference ground truth.`,
  ``,
  `Consider ONLY these biases: anchoring, premature_closure, confirmation, availability, search_satisficing, framing, over_investigation, under_investigation.`,
  `Definitions to apply:`,
  `- anchoring: fixating on an early impression despite later contradictory data.`,
  `- premature_closure: stopping the workup once one diagnosis seems to fit, leaving red flags/alternatives unexplored.`,
  `- confirmation: seeking/weighing only data that supports a favoured diagnosis.`,
  `- availability: over-weighting a diagnosis that is recent/memorable rather than likely.`,
  `- search_satisficing: stopping after one finding (e.g. one abnormality) and missing a second problem.`,
  `- framing: being swayed by how the presentation was framed rather than the clinical facts.`,
  `- over_investigation: ordering tests with no reasonable indication.`,
  `- under_investigation: failing to order tests clearly indicated for the presentation/red flags.`,
  ``,
  `RULES:`,
  `- Flag a bias ONLY when the pathway shows concrete evidence of it. Do not invent biases.`,
  `- A diagnosis differing from the final answer is NOT itself evidence of bias.`,
  `- For each bias present, cite the specific step(s) and give one actionable corrective tip.`,
  ``,
  `Reply with ONLY this JSON: {"summary":string,"biases":[{"type":string,"present":true,"evidence":string,"severity":"low"|"moderate"|"high","correctiveFeedback":string}]}.`,
  `Include only biases that ARE present.`,
].join("\n");

function parse(json: unknown, _pathway: DecisionPathway): BiasAnalysis {
  const o = (json ?? {}) as Record<string, unknown>;
  const rows = Array.isArray(o.biases) ? (o.biases as Record<string, unknown>[]) : [];
  const biases = rows
    .map((b): DetectedBias | null => {
      const type = String(b.type) as BiasType;
      if (!BIAS_TYPES.includes(type)) return null;
      return {
        type,
        present: b.present !== false,
        evidence: typeof b.evidence === "string" ? b.evidence : "",
        severity: (["low", "moderate", "high"] as const).includes(String(b.severity) as "low")
          ? (String(b.severity) as DetectedBias["severity"]) : "moderate",
        correctiveFeedback: typeof b.correctiveFeedback === "string" ? b.correctiveFeedback : "",
      };
    })
    .filter((b): b is DetectedBias => b !== null && b.present);
  return { summary: typeof o.summary === "string" ? o.summary : "", biases };
}
