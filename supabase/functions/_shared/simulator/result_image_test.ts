import { assert, assertEquals, assertThrows } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { FILM_SHEET, type FilmMotion, filmMotion, filmPlanRequest, filmPlanSystem, filmPrompt, isImageType, normaliseFilmPlan, resultImages, scanPrompt } from "./result_image.ts";
import { bootstrapPatientState, caseTruthFromStored } from "./runtime.ts";
import { CaseDrivenSystems } from "./deterministic.ts";
import { SimulationEngine } from "./engine.ts";

Deno.test("a scan prompt carries the whole description, the patient and the no-text rule", () => {
  const p = scanPrompt({ type: "ct", name: "Head CT", description: "Axial slice. Left-sided finding.", age: 60, sex: "male" });
  for (const s of ["CT slice", "Head CT, 60-year-old male patient", "Axial slice. Left-sided finding.", "No text"]) assert(p.includes(s), s);
  assert(!scanPrompt({ type: "xray", name: "X", description: "d" }).includes(" patient.\n"));
  assert(!isImageType("ecg") && isImageType("mri") && !isImageType("lab") && !isImageType(undefined));
});

Deno.test("moving scans get a film, single pictures stay stills", () => {
  const films: [string, string, string | null][] = [
    ["ct", "CT Head", "scroll"], ["mri", "MRI Brain", "scroll"], ["ultrasound", "Transthoracic Echocardiogram (TTE)", "beat"],
    ["ultrasound", "Abdominal Ultrasound", "sweep"], ["angiogram", "Invasive Coronary Angiography", "run"],
    ["mammogram", "Digital Breast Tomosynthesis", "scroll"], ["nuclear", "DaTscan / SPECT", "scroll"], ["xray", "Barium Swallow", "run"],
    ["xray", "Chest X-ray", null], ["mammogram", "Screening Mammography", null], ["nuclear", "Thyroid Scan", null],
  ];
  for (const [type, name, m] of films) assertEquals(filmMotion(type, name), m, name);
  assert(FILM_SHEET % 3 === 0 && FILM_SHEET % 16 === 0);
  const plan = { view: "Axial, one window.", frames: Array.from({ length: 9 }, (_, i) => `Level ${i + 1} left-sided finding.`) };
  for (const type of ["xray", "ct", "mri", "ultrasound", "angiogram", "mammogram", "nuclear"]) {
    const p = filmPrompt({ type, name: "Scan", description: "d", age: 60, sex: "male" }, "scroll", plan);
    for (const s of ["3 columns by 3 rows", "Each panel is one ", "60-year-old male", "Axial, one window.", "Panel 1: Level 1 ", "Panel 9: Level 9 left-sided finding.", "No text"]) assert(p.includes(s), `${type}: ${s}`);
    assert(!p.includes("A single"), type);
  }
});

Deno.test("a film is planned frame by frame, and a plan without nine frames is refused", () => {
  for (const m of ["scroll", "beat", "sweep", "run"] as FilmMotion[]) {
    const p = filmPlanSystem(m);
    for (const s of ["exactly nine strings", "in all nine frames or in none", "Never name the diagnosis"]) assert(p.includes(s), `${m}: ${s}`);
    assert(!p.includes("undefined"));
  }
  assert(filmPlanRequest({ type: "ct", name: "CT", description: "Words.", age: 60, sex: "male" }).includes("60-year-old male patient)\n\nDescription:\nWords."));
  const frames = Array(9).fill(" a\n b ");
  assertEquals(normaliseFilmPlan({ view: " v ", frames }), { view: "v", frames: Array(9).fill("a b") });
  for (const bad of [null, "x", {}, { view: "v" }, { view: "", frames }, { view: "v", frames: frames.slice(1) }, { view: "v", frames: [...frames, "a"] }, { view: "v", frames: [...frames.slice(1), " "] }, { view: "v", frames: [...frames.slice(1), 3] }])
    assertThrows(() => normaliseFilmPlan(bad));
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

Deno.test("a child is drawn as a child, by months for a baby; an adult isn't mentioned", () => {
  const plan = { view: "v", frames: Array(9).fill("f") };
  const x = (o: object) => ({ type: "xray", name: "X", description: "d", ...o });
  assert(scanPrompt(x({ age: 0, ageMonths: 3, sex: "female" })).includes("X, 3-month-old female patient."));
  assert(scanPrompt(x({ age: 0 })).includes("baby under 1 year old"));
  assert(scanPrompt(x({ age: 7 })).includes("THE PATIENT IS A CHILD (7-year-old)"));
  assert(filmPrompt(x({ type: "ct", age: 2 }), "scroll", plan).includes("THE PATIENT IS A CHILD"));
  assert(filmPlanRequest(x({ age: 0, ageMonths: 4 })).includes("4-month-old patient"));
  for (const age of [16, 60, undefined]) assert(!scanPrompt(x({ age })).includes("A CHILD"));
  assert(scanPrompt(x({ age: 60, ageMonths: 3 })).includes("60-year-old"));
});

Deno.test("sides, whole heart walls and even contrast are spelled out", () => {
  const plan = { view: "v", frames: Array(9).fill("f") };
  const scan = (type: string) => ({ type, name: "Scan", description: "d", age: 60 });
  assert(scanPrompt(scan("xray")).includes("RIGHT side is the LEFT half of the picture"));
  assert(scanPrompt(scan("xray")).includes("AIR IS ALWAYS THE DARKEST") && !scanPrompt(scan("ct")).includes("AIR IS ALWAYS THE DARKEST"));
  assert(filmPrompt(scan("mri"), "scroll", plan).includes("RIGHT side is the LEFT half of the picture"));
  for (const m of ["scroll", "beat", "sweep", "run"] as FilmMotion[]) assert(filmPlanSystem(m).includes("right side is the LEFT half of the picture"));
  assert(filmPrompt(scan("ultrasound"), "beat", plan).includes("MIDDLE WALL STAYS WHOLE"));
  assert(filmPrompt(scan("ct"), "scroll", plan).includes("evenly bright") && !filmPrompt(scan("mri"), "scroll", plan).includes("evenly bright"));
});

Deno.test("only a beating heart is told how its valves open and close", () => {
  const plan = { view: "v", frames: Array(9).fill("f") };
  const scan = { type: "ultrasound", name: "Transthoracic Echocardiogram (TTE)", description: "d" };
  assert(filmPrompt(scan, "beat", plan).includes("VALVES MUST VISIBLY OPEN"));
  for (const m of ["scroll", "sweep", "run"] as FilmMotion[]) assert(!filmPrompt(scan, m, plan).includes("VALVES"));
  assert(filmPlanSystem("beat").includes("open in frames 6 to 8") && filmPlanSystem("beat").includes("Stay in greyscale"));
  assert(filmPrompt(scan, "beat", plan).includes("a mitral leak fills the LOWER RIGHT chamber"));
});
