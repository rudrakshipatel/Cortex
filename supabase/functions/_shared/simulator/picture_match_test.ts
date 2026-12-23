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

// deno-lint-ignore no-explicit-any
const engineFor = (raw: Record<string, unknown>, deps: any = {}) => {
  const truth = caseTruthFromStored({ history: {}, physical_exam: {}, vital_signs: {}, diagnosis: "D", ...raw });
  return new SimulationEngine({ state: bootstrapPatientState("e", "c", {}, truth), truth, systems: new CaseDrivenSystems(), ...deps } as never);
};

Deno.test("an order by catalogue name gets the case's result and picture; other orders are untouched", async () => {
  const make = (url?: string, ecg = "Sinus rhythm. ST elevation of 3 mm in V2-V4.") => {
    const asked: string[] = [];
    const engine = engineFor({
      investigations: { "Non-Contrast Head CT Scan": "Written finding.", "12-Lead Electrocardiogram": ecg, "Chest X-Ray": "Clear." },
      investigation_images: [
        { investigation: "Non-Contrast Head CT Scan", type: "ct", description: "d", ...(url ? { url } : {}) },
        { investigation: "12-Lead Electrocardiogram", type: "ecg", description: "d", url: "https://x/ecg.jpg" },
      ],
    }, { investigationInference: (i: { requestedName: string; key: string }) => {
      asked.push(i.requestedName);
      return Promise.resolve({ key: i.key, name: i.requestedName, result: "inferred" });
    } });
    return { engine, asked };
  };
  const { engine, asked } = make("https://x/a.jpg");
  const ct = await engine.orderInvestigation("CT Head");
  assertEquals([ct.result?.name, ct.result?.result, ct.result?.imageUrl], ["Non-Contrast Head CT Scan", "Written finding.", "https://x/a.jpg"]);
  // The ECG is always the case's own, so it agrees with the monitor; it never has a picture.
  const ecg = (await engine.orderInvestigation("12-lead ECG")).result!;
  assertEquals([ecg.result.startsWith("Sinus rhythm."), ecg.imageUrl, ecg.category, ecg.abnormal], [true, undefined, "ecg", true]);
  assertEquals((await engine.orderInvestigation("Portable CXR")).result?.result, "inferred");   // no picture: as before
  assertEquals(asked, ["Portable CXR"]);
  assertEquals(engine.getState().student.investigations.map((i) => i.key), ["CT Head", "12-lead ECG", "Portable CXR"]); // scoring sees what was ordered

  const before = make(undefined, "Not indicated in this presentation.");
  assertEquals((await before.engine.orderInvestigation("CT Head")).result?.result, "inferred"); // picture not made yet
  assertEquals((await before.engine.orderInvestigation("12-lead ECG")).result?.result, "inferred"); // the case has no ECG
  const normal = make(undefined, "Normal sinus rhythm, no acute ST-T changes.");
  assertEquals((await normal.engine.orderInvestigation("12-lead ECG")).result?.abnormal, false);
});

Deno.test("a scan ordered in conversation points to the picture; an ECG says its finding", async () => {
  const say = async (test: string, url?: string) => {
    const engine = engineFor({ investigations: { [test]: "Written finding." },
      investigation_images: [{ investigation: test, type: "ct", description: "d", ...(url ? { url } : {}) }] });
    engine.transitionTo("history"); engine.transitionTo("examination");
    return await new Orchestrator({ engine, rubric: {}, router: {} } as never).handleText(`order an ${test}`);
  };
  const said = (await say("ecg", "https://x/a.jpg"));
  assertEquals([said.intent, said.reply?.includes("Written finding")], ["investigate", true]);
});
