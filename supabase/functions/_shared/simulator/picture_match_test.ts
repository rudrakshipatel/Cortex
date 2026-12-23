import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { matchPictured } from "./picture_match.ts";
import { bootstrapPatientState, caseTruthFromStored } from "./runtime.ts";
import { CaseDrivenSystems } from "./deterministic.ts";
import { SimulationEngine } from "./engine.ts";
import { Orchestrator } from "./orchestrator.ts";

const CASE = [
  "12-Lead Electrocardiogram", "Non-Contrast Head CT Scan", "CT Angiography (CTA) Head and Neck", "Portable Chest X-Ray (AP)",
  "CT Pulmonary Angiography (CTPA)", "CT Abdomen and Pelvis with IV Contrast", "MRI Brain with and without IV Gadolinium",
  "Transthoracic Echocardiogram (TTE)", "Bilateral Lower Extremity Venous Duplex Ultrasound", "Right Upper Quadrant Abdominal Ultrasound",
  "Bilateral Hand and Wrist Radiographs (AP and Oblique)", "Carotid Duplex Ultrasonography", "Pelvic Transvaginal Ultrasound (TVUS)",
];

Deno.test("catalogue orders find the case's own pictured test", () => {
  const want: Record<string, string> = {
    "12-lead ECG": CASE[0], "ecg": CASE[0], "CT Head": CASE[1], "Chest X-ray": CASE[3], "CT Pulmonary Angiogram": CASE[4],
    "CT Abdomen/Pelvis": CASE[5], "MRI Brain": CASE[6], "Echocardiogram": CASE[7], "Venous Doppler": CASE[8],
    "Abdominal Ultrasound": CASE[9], "Limb X-ray": CASE[10], "Carotid Doppler": CASE[11], "Pelvic Ultrasound": CASE[12],
    "CTA head": CASE[2], " portable chest x-ray (ap) ": CASE[3],
  };
  for (const [order, name] of Object.entries(want)) assertEquals(matchPictured(order, CASE), name, order);
});

Deno.test("a different test never borrows a picture", () => {
  for (const order of ["CT Chest", "CT KUB", "MRI Spine", "Abdominal X-ray", "Pelvic X-ray", "V/Q Scan", "Barium Swallow", "Troponin", "CBC",
    "Transesophageal echocardiogram", "Exercise ECG", "CT head with contrast", "Repeat ECG", "Knee x-ray", "Thyroid ultrasound", "MRI"])
    assertEquals(matchPictured(order, CASE.filter((c) => order !== "MRI" || !c.startsWith("MRI"))), null, order);
  assertEquals(matchPictured("CT Head", ["CT Angiography Head"]), null);
  assertEquals(matchPictured("Left knee x-ray", ["Right Knee X-Ray"]), null);
  assertEquals(matchPictured("MRI cervical spine", ["MRI Lumbar Spine"]), null);
  assertEquals(matchPictured("12-lead ECG", []), null);
  assertEquals(matchPictured("CT Pulmonary Angiogram", ["CT Angiography Chest (Aortic Dissection Protocol)"]), null);
  assertEquals(matchPictured("CT", ["Head CT", "Chest CT"]), null);
});

Deno.test("an order by catalogue name gets the case's result and picture; other orders are untouched", async () => {
  const make = (url?: string) => {
    const truth = caseTruthFromStored({
      history: {}, physical_exam: {}, vital_signs: {}, diagnosis: "D",
      investigations: { "12-Lead Electrocardiogram": "Written finding.", "Head CT": "Clear." },
      investigation_images: [{ investigation: "12-Lead Electrocardiogram", type: "ecg", description: "d", ...(url ? { url } : {}) }],
    });
    const asked: string[] = [];
    const investigationInference = (i: { requestedName: string; key: string }) => {
      asked.push(i.requestedName);
      return Promise.resolve({ key: i.key, name: i.requestedName, result: "inferred" });
    };
    const engine = new SimulationEngine({ state: bootstrapPatientState("e", "c", {}, truth), truth, systems: new CaseDrivenSystems(), investigationInference } as never);
    return { engine, asked };
  };
  const { engine, asked } = make("https://x/a.jpg");
  const ecg = await engine.orderInvestigation("12-lead ECG");
  assertEquals([ecg.result?.name, ecg.result?.result, ecg.result?.imageUrl], ["12-Lead Electrocardiogram", "Written finding.", "https://x/a.jpg"]);
  assertEquals((await engine.orderInvestigation("CT Head")).result?.result, "inferred");      // no picture: as before
  assertEquals(asked, ["CT Head"]);
  assertEquals(engine.getState().student.investigations.map((i) => i.key), ["12-lead ECG", "CT Head"]); // scoring sees what was ordered

  const before = make();                                                                       // picture not made yet: as before
  assertEquals((await before.engine.orderInvestigation("12-lead ECG")).result?.result, "inferred");
});

Deno.test("a test ordered in conversation points to the picture instead of saying the finding", async () => {
  const say = async (url?: string) => {
    const truth = caseTruthFromStored({
      history: {}, physical_exam: {}, vital_signs: {}, diagnosis: "D", investigations: { "ecg": "Written finding." },
      investigation_images: [{ investigation: "ecg", type: "ecg", description: "d", ...(url ? { url } : {}) }],
    });
    const engine = new SimulationEngine({ state: bootstrapPatientState("e", "c", {}, truth), truth, systems: new CaseDrivenSystems() } as never);
    engine.transitionTo("history"); engine.transitionTo("examination");
    return await new Orchestrator({ engine, rubric: {}, router: {} } as never).handleText("order an ECG");
  };
  const pictured = await say("https://x/a.jpg");
  assertEquals([pictured.intent, pictured.reply?.includes("Written finding"), pictured.reply?.includes("Chart")], ["investigate", false, true]);
  assertEquals((await say()).reply?.includes("Written finding"), true);
});
