// The live monitor draws what the case's ECG shows, in the lead where it is seen.
//   deno test --no-check supabase/functions/_shared/simulator/ecg_test.ts
import { ecgIsAbnormal, extractEcgPattern, statedEcg } from "./ecg.ts";
import { bootstrapPatientState, caseTruthFromStored } from "./runtime.ts";
import { CaseDrivenSystems } from "./deterministic.ts";
import { SimulationEngine } from "./engine.ts";
import { Orchestrator } from "./orchestrator.ts";

const from = (ecg: string, extra: Record<string, unknown> = {}) =>
  extractEcgPattern({ investigations: { "12-Lead ECG": ecg }, ...extra });
const sorted = (v: unknown) => JSON.stringify(v, (_k, x) => x && typeof x === "object" && !Array.isArray(x) ? Object.fromEntries(Object.entries(x).sort()) : x);
function same(got: unknown, want: unknown, what: string) {
  if (sorted(got) !== sorted(want)) throw new Error(`${what}: got ${sorted(got)}, want ${sorted(want)}`);
}
const NORMAL = { lead: "II", rhythm: "sinus" };

Deno.test("the case's own monitor_ecg wins over its wording, checked and clamped", () => {
  const monitor_ecg = { lead: "V3", rhythm: "sinus", st_mm: 40, t_wave: "peaked", signs: ["q_waves", "made_up"], pr_ms: "long", finding: "SECRET WORDS" };
  same(from("Atrial fibrillation.", { monitor_ecg }), { lead: "V3", rhythm: "sinus", st_mm: 6, t_wave: "peaked", signs: ["q_waves"] }, "stated");
  same(statedEcg({ lead: "II", rhythm: "sinus", st_mm: 0, signs: [], st_shape: "concave" }), NORMAL, "a stated normal ECG");
  for (const bad of [undefined, null, "x", [], {}, { lead: "V9", rhythm: "sinus" }, { lead: "II", rhythm: "odd" }]) same(statedEcg(bad), undefined, "unusable");
  same(from("Atrial fibrillation.", { monitor_ecg: { lead: "V9" } }).rhythm, "afib", "unusable section: the wording is read");
});

Deno.test("no ECG in the case, or a normal one: normal sinus rhythm in lead II", () => {
  same(extractEcgPattern({}), NORMAL, "empty case");
  same(from("Normal sinus rhythm, 76 bpm, no acute ST-T segment changes."), NORMAL, "normal");
  same(extractEcgPattern({ physical_exam: { Cardiovascular: "Regular rate and rhythm." } }), NORMAL, "regular exam");
});

Deno.test("things the ECG rules out are not drawn", () => {
  for (const t of [
    "Sinus tachycardia, 118 bpm. No ST elevation or depression. No atrial fibrillation.",
    "Sinus tachycardia, normal PR interval (158 ms), no evidence of AV block, bundle branch block, or acute ST-T changes.",
    "Sinus tachycardia. Normal intervals, no peaked T-waves or ischemic ST-segment deviations.",
    "Sinus rhythm. Normal PR and QRS duration (88 ms).",
    "Sinus rhythm without delta waves, U waves, or pathological Q waves.",
  ]) same(from(t), NORMAL, t);
});

Deno.test("atrial fibrillation from the ECG, the pulse or the exam", () => {
  same(from("Irregularly irregular narrow-complex tachycardia, absence of distinct P waves.").rhythm, "afib", "ECG wording");
  same(from("Irregularly irregular tachycardia, absence of distinct P waves, diffuse non-specific ST-T wave depressions. No acute ST-elevation."),
    { lead: "II", rhythm: "afib", st_mm: -1 }, "rate-related ST depression");
  same(from("Atrial Fibrillation with controlled ventricular response.", { physical_exam: { Cardiovascular: "Regular rhythm." } }).rhythm, "afib", "ECG beats exam");
  same(extractEcgPattern({ vital_signs: { HR: "154 bpm, irregularly irregular" } }).rhythm, "afib", "pulse only");
  same(from("Normal sinus rhythm.", { diagnosis: "Paroxysmal atrial fibrillation" }).rhythm, "sinus", "ECG beats diagnosis");
});

Deno.test("a STEMI shows its elevation, in the lead where it is", () => {
  same(from("Sinus rhythm at 90 bpm. 3 to 5 mm convex ST-segment elevations in leads V1 through V4 with hyperacute T waves in V2-V4. Reciprocal ST-segment depressions of 1 mm in leads II, III, and aVF."),
    { lead: "V3", rhythm: "sinus", st_mm: 4, t_wave: "peaked" }, "anterior");
  same(from("ST-segment elevation in leads II, III and aVF with reciprocal changes in I and aVL."), { lead: "II", rhythm: "sinus", st_mm: 2 }, "inferior");
  same(from("Sinus rhythm. 2.5 mm ST elevation in the lateral leads."), { lead: "V5", rhythm: "sinus", st_mm: 2.5 }, "a region instead of leads");
  same(from("Sinus rhythm with 2 mm ST depression and T wave inversion in V4-V6. No ST elevation."), { lead: "V5", rhythm: "sinus", st_mm: -2, t_wave: "inverted" }, "ischaemia");
});

Deno.test("other findings, each in its lead", () => {
  same(from("Sinus tachycardia. Peaked, symmetric T waves in precordial leads V3-V5; no widening of QRS or loss of P waves."),
    { lead: "V3", rhythm: "sinus", t_wave: "peaked" }, "peaked T");
  same(from("Widespread, diffuse concave ST-segment elevation across leads I, II, aVF, V2-V6 with PR-segment depression. Reciprocal ST-segment depression in lead aVR."),
    { lead: "II", rhythm: "sinus", st_mm: 2, st_shape: "concave", signs: ["pr_depression"] }, "pericarditis");
  same(from("Sinus tachycardia, left ventricular hypertrophy. Pathological Q waves in V1-V3."), { lead: "V3", rhythm: "sinus", signs: ["q_waves", "lvh"] }, "old infarct with LVH");
  same(from("Sinus rhythm, right bundle branch block."), { lead: "V1", rhythm: "sinus", signs: ["rbbb"] }, "RBBB");
  same(from("Sinus rhythm, left bundle branch block, QRS 150 ms."), { lead: "V6", rhythm: "sinus", signs: ["lbbb"], qrs_ms: 150 }, "LBBB");
  same(from("Sinus rhythm, short PR interval, delta waves."), { lead: "II", rhythm: "sinus", signs: ["delta_wave"] }, "WPW");
  same(from("Sinus rhythm, prolonged QTc of 540 ms, flattened T waves and prominent U waves."), { lead: "II", rhythm: "sinus", t_wave: "flat", signs: ["u_wave"], qtc_ms: 540 }, "low potassium");
  same(from("Sinus bradycardia with Osborn waves.").signs, ["osborn_wave"], "cold");
});

Deno.test("conduction, voltage and rhythm", () => {
  same(from("Sinus tachycardia, PR interval prolonged at 230 ms (first-degree AV block). No acute ischemic ST-elevation or depression."), { ...NORMAL, pr_ms: 230 }, "first degree");
  same(from("Sinus bradycardia at 52 bpm, low voltage QRS complexes, no acute ST-T wave abnormalities."), { ...NORMAL, signs: ["low_voltage"] }, "low voltage");
  for (const [t, r] of [
    ["Third-degree AV block.", "complete_block"], ["Mobitz type I (Wenckebach).", "mobitz1"], ["Mobitz II second-degree block.", "mobitz2"],
    ["Ventricular tachycardia.", "vt"], ["Supraventricular tachycardia, 180 bpm.", "svt"], ["Atrial flutter with 2:1 conduction.", "flutter"],
    ["Torsades de pointes.", "torsades"], ["Ventricular fibrillation.", "vf"], ["Junctional rhythm.", "junctional"], ["Ventricular paced rhythm.", "paced"],
  ]) same(from(t).rhythm, r, t);
});

Deno.test("the written result is tagged normal or abnormal to match", () => {
  const tag = (t: string) => ecgIsAbnormal({ investigations: { ECG: t } }, t);
  same([tag("Normal sinus rhythm."), tag("Sinus rhythm, no ST elevation, no tachycardia.")], [false, false], "normal");
  same([tag("Sinus tachycardia."), tag("Atrial fibrillation."), tag("ST elevation in V2.")], [true, true, true], "abnormal");
});

Deno.test("the monitor snapshot carries it, never its words, and survives a case without an ECG", () => {
  const monitor_ecg = { lead: "V2", rhythm: "sinus", st_mm: 3, finding: "SECRET WORDS" };
  for (const [extra, want] of [[{ investigations: { ECG: "Atrial fibrillation." } }, "II afib"], [{}, "II sinus"], [{ monitor_ecg }, "V2 sinus"]] as const) {
    const truth = caseTruthFromStored({ diagnosis: "X", vital_signs: { HR: "90 bpm", BP: "120/80" }, investigations: {}, ...extra });
    const engine = new SimulationEngine({
      state: bootstrapPatientState("e", "c", {}, truth), truth, systems: new CaseDrivenSystems(),
      // deno-lint-ignore no-explicit-any
      router: {} as any,
    });
    // deno-lint-ignore no-explicit-any
    const snap = new Orchestrator({ engine, router: {} as any, rubric: {} as any }).snapshot();
    same(`${snap.ecg?.lead} ${snap.ecg?.rhythm}`, want, "snapshot");
    if (JSON.stringify(snap).includes("SECRET")) throw new Error("the finding's words reached the player");
  }
});
