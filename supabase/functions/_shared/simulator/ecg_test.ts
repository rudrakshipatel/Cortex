// The live monitor draws the rhythm the case describes, and a normal trace otherwise.
//   deno test --no-check supabase/functions/_shared/simulator/ecg_test.ts
import { extractEcgPattern } from "./ecg.ts";
import { bootstrapPatientState, caseTruthFromStored } from "./runtime.ts";
import { CaseDrivenSystems } from "./deterministic.ts";
import { SimulationEngine } from "./engine.ts";
import { Orchestrator } from "./orchestrator.ts";

const from = (ecg: string, extra: Record<string, unknown> = {}) =>
  extractEcgPattern({ investigations: { "12-Lead ECG": ecg }, ...extra });
function same(got: unknown, want: unknown, what: string) {
  if (JSON.stringify(got) !== JSON.stringify(want)) throw new Error(`${what}: got ${JSON.stringify(got)}, want ${JSON.stringify(want)}`);
}

Deno.test("no ECG in the case, or a normal one: normal sinus rhythm", () => {
  same(extractEcgPattern({}), { rhythm: "sinus" }, "empty case");
  same(from("Normal sinus rhythm, 76 bpm, no acute ST-T segment changes."), { rhythm: "sinus" }, "normal");
  same(extractEcgPattern({ physical_exam: { Cardiovascular: "Regular rate and rhythm." } }), { rhythm: "sinus" }, "regular exam");
});

Deno.test("things the ECG rules out are not drawn", () => {
  same(from("Sinus tachycardia, 118 bpm. No ST elevation or depression. No atrial fibrillation."), { rhythm: "sinus" }, "no AF");
  same(from("Sinus tachycardia, normal PR interval (158 ms), no evidence of AV block, bundle branch block, or acute ST-T changes."), { rhythm: "sinus" }, "no blocks");
  same(from("Sinus tachycardia. Normal intervals, no peaked T-waves or ischemic ST-segment deviations."), { rhythm: "sinus" }, "no peaked T");
  same(from("Sinus rhythm. Normal PR and QRS duration (88 ms)."), { rhythm: "sinus" }, "normal durations");
});

Deno.test("atrial fibrillation from the ECG, the pulse or the exam", () => {
  same(from("Irregularly irregular narrow-complex tachycardia, absence of distinct P waves.").rhythm, "afib", "ECG wording");
  same(from("Irregularly irregular tachycardia, absence of distinct P waves, diffuse non-specific ST-T wave depressions. No acute ST-elevation."), { rhythm: "afib", stMm: -1 }, "rate-related ST depression");
  same(from("Atrial Fibrillation with controlled ventricular response.", { physical_exam: { Cardiovascular: "Regular rhythm." } }).rhythm, "afib", "ECG beats exam");
  same(extractEcgPattern({ vital_signs: { HR: "154 bpm, irregularly irregular" } }).rhythm, "afib", "pulse only");
  same(from("Normal sinus rhythm.", { diagnosis: "Paroxysmal atrial fibrillation" }).rhythm, "sinus", "ECG beats diagnosis");
});

Deno.test("only what lead II would show", () => {
  same(from("Normal sinus rhythm at 96 bpm. 3.5 to 4.5 mm convex ST-segment elevations in leads V1 and V2 with hyperacute T waves. Reciprocal ST-segment depressions of 1.5 mm in leads II, III, and aVF."),
    { rhythm: "sinus", stMm: -1.5 }, "anterior infarct: reciprocal depression in II");
  same(from("ST-segment elevation in leads II, III and aVF with reciprocal changes."), { rhythm: "sinus", stMm: 2 }, "inferior infarct");
  same(from("Sinus tachycardia. Peaked, symmetric T waves in precordial leads V3-V5; no widening of QRS or loss of P waves."), { rhythm: "sinus" }, "peaked T elsewhere");
  same(from("Sinus rhythm with tall peaked T waves throughout."), { rhythm: "sinus", tWave: "peaked" }, "peaked T everywhere");
  same(from("Widespread, diffuse concave ST-segment elevation across leads I, II, aVF, V2-V6 with PR-segment depression. Reciprocal ST-segment depression in lead aVR."),
    { rhythm: "sinus", stMm: 2, concaveSt: true, prDepressed: true }, "pericarditis");
});

Deno.test("conduction and voltage", () => {
  same(from("Sinus tachycardia, PR interval prolonged at 230 ms (first-degree AV block). No acute ischemic ST-elevation or depression."), { rhythm: "sinus", prMs: 230 }, "first degree");
  same(from("Sinus bradycardia at 52 bpm, low voltage QRS complexes, no acute ST-T wave abnormalities."), { rhythm: "sinus", lowVoltage: true }, "low voltage");
  same(from("Third-degree AV block.").rhythm, "complete_block", "complete block");
  same(from("Mobitz type I (Wenckebach).").rhythm, "mobitz1", "mobitz 1");
  same(from("Mobitz II second-degree block.").rhythm, "mobitz2", "mobitz 2");
  same(from("Ventricular tachycardia.").rhythm, "vt", "VT");
  same(from("Supraventricular tachycardia, 180 bpm.").rhythm, "svt", "SVT");
  same(from("Atrial flutter with 2:1 conduction.").rhythm, "flutter", "flutter");
  same(from("Sinus rhythm, left bundle branch block.").qrsMs, 140, "LBBB");
});

Deno.test("the monitor snapshot carries it, and survives a case without an ECG", () => {
  for (const [ecg, want] of [["Atrial fibrillation.", "afib"], [undefined, "sinus"]] as const) {
    const raw = { diagnosis: "X", vital_signs: { HR: "90 bpm", BP: "120/80" }, investigations: ecg ? { ECG: ecg } : {} };
    const truth = caseTruthFromStored(raw);
    const engine = new SimulationEngine({
      state: bootstrapPatientState("e", "c", {}, truth), truth, systems: new CaseDrivenSystems(),
      // deno-lint-ignore no-explicit-any
      router: {} as any,
    });
    // deno-lint-ignore no-explicit-any
    const o = new Orchestrator({ engine, router: {} as any, rubric: {} as any });
    same(o.snapshot().ecg?.rhythm, want, "snapshot");
  }
});
