// =============================================================================
// Cortex — Decision Pathway compiler
//
// Turns the raw event log + Patient State into a structured, chronological view
// of everything the student did and, crucially, WHAT WAS KNOWN at each step. The
// Clinical Reasoning and Cognitive Bias agents analyse this whole pathway — not
// just the final diagnosis — so they can judge whether each decision was
// defensible given the information available at that point.
// =============================================================================

import type { PatientState } from "../patient_state.ts";

export interface PathwayStep {
  atMin: number;
  kind:
    | "question" | "examination" | "investigation_order" | "investigation_result"
    | "differential" | "diagnosis" | "treatment" | "complication" | "physiology";
  detail: string;
  /** How much information was available when this step was taken. */
  known: { findings: number; results: number };
}

export interface DecisionPathway {
  presentingComplaint: string;
  demographics: { age: number; sex: string; occupation?: string };
  durationMin: number;

  timeline: PathwayStep[];

  historyObtained: { questionsAsked: string[]; factsRevealed: string[] };
  examinationsPerformed: { system: string; technique?: string; findings: string[] }[];
  investigations: {
    ordered: string[];
    results: { name: string; result: string; abnormal?: boolean; critical?: boolean }[];
  };
  differentials: { name: string; likelihood?: string; source: string }[];
  finalDiagnosis?: string;
  treatments: { name: string; route?: string; harmful?: boolean }[];
  errorsDetected: { detail: string; category: string; harmful?: boolean }[];

  /** Reference truth — for the EVALUATOR only, to judge defensibility. Never sent
   *  to the patient/conversation model. */
  groundTruth: { correctDiagnosis: string; redFlags: string[] };
}

function resultToText(r: string | Record<string, unknown>): string {
  return typeof r === "string" ? r : JSON.stringify(r);
}

export function buildDecisionPathway(state: PatientState): DecisionPathway {
  // Chronological timeline from the event log, tagging info-available at each step.
  let findingsSeen = 0;
  let resultsSeen = 0;
  const timeline: PathwayStep[] = [];

  for (const e of state.eventHistory) {
    const known = { findings: findingsSeen, results: resultsSeen };
    switch (e.type) {
      case "student.question":
        timeline.push({ atMin: e.atMin, kind: "question", detail: String(e.data.text ?? ""), known });
        break;
      case "engine.exam.result": {
        const fs = (e.data.findings as { finding: string }[] | undefined) ?? [];
        findingsSeen += fs.length;
        timeline.push({ atMin: e.atMin, kind: "examination", detail: `${e.data.system}: ${fs.map((f) => f.finding).join("; ")}`, known });
        break;
      }
      case "student.investigation.order":
        timeline.push({ atMin: e.atMin, kind: "investigation_order", detail: String(e.data.key ?? ""), known });
        break;
      case "engine.investigation.result":
        if (e.data.delivered) { resultsSeen += 1; timeline.push({ atMin: e.atMin, kind: "investigation_result", detail: String(e.data.key ?? ""), known }); }
        break;
      case "student.differential":
        timeline.push({ atMin: e.atMin, kind: "differential", detail: String(e.data.name ?? ""), known });
        break;
      case "student.diagnosis":
        timeline.push({ atMin: e.atMin, kind: "diagnosis", detail: `${e.data.name}${e.data.correct === false ? " (≠ final dx)" : ""}`, known });
        break;
      case "student.treatment":
        timeline.push({ atMin: e.atMin, kind: "treatment", detail: String(e.data.drug ?? (e.data.order as { rawDrug?: string })?.rawDrug ?? ""), known });
        break;
      case "engine.error.detected":
        if (e.data.complication) timeline.push({ atMin: e.atMin, kind: "complication", detail: String(e.data.name ?? e.data.complication), known });
        break;
    }
  }

  return {
    presentingComplaint: state.presentingComplaint,
    demographics: { age: state.demographics.age, sex: state.demographics.sex, occupation: state.demographics.occupation },
    durationMin: state.timeElapsedMin,
    timeline,
    historyObtained: {
      questionsAsked: state.student.questions.map((q) => q.text),
      factsRevealed: state.history.map((h) => `${h.domain}: ${h.text}`),
    },
    examinationsPerformed: dedupeExams(state),
    investigations: {
      ordered: state.student.investigations.map((i) => i.key),
      results: state.investigationResults
        .filter((r) => (r.resultedAtMin ?? 0) <= state.timeElapsedMin)
        .map((r) => ({ name: r.name, result: resultToText(r.result), abnormal: r.abnormal, critical: r.critical })),
    },
    differentials: state.differentials.map((d) => ({ name: d.name, likelihood: d.likelihood, source: d.source })),
    finalDiagnosis: state.confirmedDiagnosis,
    treatments: state.medications.map((m) => ({ name: m.name, route: m.route, harmful: undefined })),
    errorsDetected: state.student.errors.map((e) => ({ detail: e.detail, category: e.category, harmful: e.harmful })),
    groundTruth: { correctDiagnosis: state.hidden.correctDiagnosis, redFlags: state.hidden.redFlags },
  };
}

function dedupeExams(state: PatientState): { system: string; technique?: string; findings: string[] }[] {
  const bySystem = new Map<string, { system: string; technique?: string; findings: string[] }>();
  for (const f of state.examFindings) {
    const cur = bySystem.get(f.system) ?? { system: f.system, technique: f.technique, findings: [] };
    cur.findings.push(f.finding);
    bySystem.set(f.system, cur);
  }
  return [...bySystem.values()];
}
