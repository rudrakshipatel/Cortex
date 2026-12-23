import { assert, assertEquals, assertThrows } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { isImageType, normaliseEcg12, resultImages, scanPrompt } from "./result_image.ts";
import { bootstrapPatientState, caseTruthFromStored } from "./runtime.ts";
import { CaseDrivenSystems } from "./deterministic.ts";
import { SimulationEngine } from "./engine.ts";

Deno.test("a scan prompt carries the whole description, the patient and the no-text rule", () => {
  const p = scanPrompt({ type: "ct", name: "Head CT", description: "Axial slice. Left-sided finding.", age: 60, sex: "male" });
  for (const s of ["CT slice", "Head CT, 60-year-old male patient", "Axial slice. Left-sided finding.", "No text"]) assert(p.includes(s), s);
  assert(!scanPrompt({ type: "xray", name: "X", description: "d", age: 0 }).includes("patient."));
  assert(isImageType("ecg") && isImageType("mri") && !isImageType("lab") && !isImageType(undefined));
});

Deno.test("an ECG answer is checked and clamped", () => {
  const e = normaliseEcg12({
    rhythm: "sinus", rate: 900, pr_ms: null, axis_deg: -30, bundle: "x", lvh: true,
    leads: { v2: { st_mm: 3, concave: false, t: "peaked", q: true }, avr: { st_mm: 0 }, V9: { st_mm: 2 }, II: { st_mm: 99, t: "odd" } },
    not_drawn: ["pacing spikes", 4, ""],
  });
  assertEquals(e.rate, 230);
  assertEquals(e.pr_ms, undefined);
  assertEquals([e.bundle, e.lvh, e.axis_deg], ["none", true, -30]);
  assertEquals(e.leads, { V2: { st_mm: 3, t: "peaked", q: true }, II: { st_mm: 10 } });
  assertEquals(e.not_drawn, ["pacing spikes"]);
  assertThrows(() => normaliseEcg12({ rhythm: "nonsense", rate: 70 }));
  assertThrows(() => normaliseEcg12({ rhythm: "sinus" }));
  assertThrows(() => normaliseEcg12("text"));
});

Deno.test("only finished https pictures are used", () => {
  const m = resultImages({ investigation_images: [
    { investigation: "Head CT", type: "ct", description: "d", url: "https://x/a.jpg" },
    { investigation: "Chest X-ray", type: "xray", description: "d" },
    { investigation: "MRI", type: "mri", url: "http://x/a.jpg" }, null, "x",
  ] });
  assertEquals([...m], [["head ct", { url: "https://x/a.jpg", type: "ct" }]]);
  assertEquals(resultImages({}).size, 0);
  assertEquals(resultImages({ investigation_images: "x" }).size, 0);
});

Deno.test("the picture reaches the player with its own result only, and its description never does", async () => {
  const truth = caseTruthFromStored({
    history: {}, physical_exam: {}, vital_signs: { HR: "80 bpm" }, diagnosis: "D",
    investigations: { "Head CT": "Finding text.", "Sodium": "140" },
    investigation_images: [{ investigation: "Head CT", type: "ct", description: "SECRET WORDS", url: "https://x/a.jpg" }],
  });
  const engine = new SimulationEngine({ state: bootstrapPatientState("e", "c", {}, truth), truth, systems: new CaseDrivenSystems() } as never);
  await engine.orderInvestigation("Head CT");
  await engine.orderInvestigation("Sodium");
  const [ct, na] = engine.getState().investigationResults;
  assertEquals([ct.imageUrl, ct.imageType], ["https://x/a.jpg", "ct"]);
  assertEquals([na.imageUrl, na.imageType], [undefined, undefined]);
  assert(!JSON.stringify(engine.getState()).includes("SECRET WORDS"));
});
