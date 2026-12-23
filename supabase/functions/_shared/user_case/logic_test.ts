import { assert, assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import {
  applyCorrections, ensureDiagnosisInMenu, evidenceIsSufficient, fallbackTitle, normalizeCase, parseInput,
  pickDifferential, resolveLevel, titleLeaksDiagnosis, validateCase, type EvidenceResult,
} from "./logic.ts";

const UID = "11111111-2222-3333-4444-555555555555";

Deno.test("parseInput: valid symptom request with defaults", () => {
  const r = parseInput({ mode: "symptom", topic: "  abdominal   pain ", difficulty: "random" }, UID);
  assert("input" in r);
  assertEquals(r.input.topic, "abdominal pain");
  assertEquals(r.input.minutes, 15);
  assertEquals(r.input.pdfPath, null);
});

Deno.test("parseInput: timer must be 6–20 minutes", () => {
  assert("error" in parseInput({ mode: "diagnosis", topic: "Heart failure", difficulty: "intern", minutes: 5 }, UID));
  assert("error" in parseInput({ mode: "diagnosis", topic: "Heart failure", difficulty: "intern", minutes: 21 }, UID));
  const ok = parseInput({ mode: "diagnosis", topic: "Heart failure", difficulty: "intern", minutes: 6 }, UID);
  assert("input" in ok && ok.input.minutes === 6);
});

Deno.test("parseInput: only English, known difficulty, own-folder PDF", () => {
  assert("error" in parseInput({ mode: "symptom", topic: "Cough", difficulty: "resident", language: "german" }, UID));
  assert("error" in parseInput({ mode: "symptom", topic: "Cough", difficulty: "attending" }, UID));
  assert("error" in parseInput({ mode: "symptom", topic: "Cough", difficulty: "resident", pdf_path: "someoneelse/abcdefgh.pdf" }, UID));
  assert("error" in parseInput({ mode: "symptom", topic: "Cough", difficulty: "resident", pdf_path: `${UID}/../x.pdf` }, UID));
  const ok = parseInput({ mode: "symptom", topic: "Cough", difficulty: "resident", pdf_path: `${UID}/abcdefgh12.pdf`, pdf_name: "NICE.pdf" }, UID);
  assert("input" in ok && ok.input.pdfName === "NICE.pdf");
});

Deno.test("resolveLevel: random picks each level", () => {
  assertEquals(resolveLevel("random", () => 0), "medical_student");
  assertEquals(resolveLevel("random", () => 0.5), "intern");
  assertEquals(resolveLevel("random", () => 0.999), "resident");
  assertEquals(resolveLevel("intern"), "intern");
});

Deno.test("pickDifferential avoids recent diagnoses and duplicates", () => {
  const out = pickDifferential(["Appendicitis", "appendicitis", "Cholecystitis", "Pancreatitis"], ["Appendicitis"], () => 0);
  assertEquals(out.length, 2);
  assert(!out.some((d) => d.toLowerCase() === "appendicitis"));
  // Everything recent → fall back to the full list rather than nothing.
  assertEquals(pickDifferential(["A one", "B two"], ["A one", "B two"]).length, 2);
});

Deno.test("titleLeaksDiagnosis", () => {
  assert(titleLeaksDiagnosis("A Case of Appendicitis", "Acute appendicitis"));
  assert(titleLeaksDiagnosis("Heart Failure at Night", "Heart failure"));
  assert(titleLeaksDiagnosis("The Pancreatic Pain", "Acute pancreatitis"));
  assert(!titleLeaksDiagnosis("Breathless on the Stairs", "Heart failure with reduced ejection fraction"));
  assert(!titleLeaksDiagnosis("Thirsty and Tired", "Diabetic ketoacidosis"));
  assertEquals(fallbackTitle("Sharp pain in my lower right belly since this morning."), "Sharp pain in my lower");
});

function sampleCase(): Record<string, unknown> {
  return {
    title: "Pain After Dinner",
    intro: {
      patient: { name: "Sam", age: "34", sex: "F", avatar: "nope" },
      chief_complaint: "Pain in my right side since last night.",
      specialty: "surgery",
      personality: { anxiety: "high" },
      menus: { exam: ["Abdominal"], investigations: ["FBC", "CRP"], diagnosis: ["Cholecystitis", "Gastritis"],
               treatment: ["IV antibiotics", "Discharge with antacids"] },
      guidelines: ["x"],
    },
    truth: { diagnosis: "Acute appendicitis", vital_signs: { HR: "104" }, physical_exam: { Abdominal: "RIF tenderness" },
             investigations: { FBC: "WCC 15", CRP: "80" } },
    rubric: { treatment: { appropriate: ["IV antibiotics"], harmful: ["Discharge with antacids"] } },
    source_notes: "x",
  };
}

Deno.test("normalizeCase applies the player's settings and safe defaults", () => {
  const c = normalizeCase(sampleCase(), { jobId: "abcdef12-3456-7890-abcd-ef1234567890", level: "intern", minutes: 9, rand: () => 0 });
  assertEquals(c.slug, "USR_ABCDEF1234567890");
  assertEquals(c.difficulty, "Intern");
  assertEquals(c.est_minutes, 9);
  assertEquals(c.is_published, false);
  const intro = c.intro as Record<string, Record<string, unknown> | unknown>;
  const p = intro.patient as Record<string, unknown>;
  assertEquals(p.sex, "female");
  assertEquals(p.age, 34);
  assertEquals(p.avatar, "case-img-1");
  assertEquals(intro.specialty, "Surgery");
  assertEquals(intro.countdown_minutes, 9);
  assertEquals(intro.user_made, true);
  assertEquals(intro.guidelines, undefined);
  assertEquals(c.source_notes, undefined);
});

Deno.test("validateCase + ensureDiagnosisInMenu", () => {
  const c = normalizeCase(sampleCase(), { jobId: "abcdef12-3456", level: "resident", minutes: 15 });
  assert(validateCase(c).includes("diagnosis menu lacks the correct diagnosis"));
  ensureDiagnosisInMenu(c);
  assertEquals(validateCase(c), []);
  const menus = (c.intro as Record<string, Record<string, string[]>>).menus;
  assertEquals(menus.diagnosis[0], "Acute appendicitis");
});

Deno.test("applyCorrections fixes text and keeps rubric strings in step", () => {
  const c = normalizeCase(sampleCase(), { jobId: "abcdef12-3456", level: "resident", minutes: 15 });
  const n = applyCorrections(c, [
    { field_path: "intro.menus.treatment.0", current_text: "IV antibiotics", corrected_text: "IV antibiotics and surgical review", priority: "must_fix" },
    { field_path: "truth.physical_exam.Abdominal", current_text: "RIF tenderness", corrected_text: "RIF tenderness with guarding", priority: "should_fix" },
    { field_path: "truth.vital_signs.HR", current_text: "104", corrected_text: "110", priority: "consider" },     // skipped
    { field_path: "truth.nothing.here", current_text: "x", corrected_text: "y", priority: "must_fix" },        // skipped
  ]);
  assertEquals(n, 2);
  const rubric = c.rubric as Record<string, Record<string, string[]>>;
  assertEquals(rubric.treatment.appropriate, ["IV antibiotics and surgical review"]);
  assertEquals((c.truth as Record<string, Record<string, string>>).vital_signs.HR, "104");
});

Deno.test("evidenceIsSufficient", () => {
  const mk = (n: number, keys: string[]): EvidenceResult => ({
    topic: "t",
    passages: Array.from({ length: n }, (_, i) => ({ id: `P${i + 1}`, text: "x" })),
    domains: ["pathophysiology", "clinical_presentation", "history_and_examination", "differential_diagnosis",
              "investigations", "management", "complications"]
      .map((k) => ({ key: k, coverage: keys.includes(k) ? "textbook_only" : "none", passage_ids: [] })),
  });
  assert(evidenceIsSufficient(mk(8, ["clinical_presentation", "investigations", "management", "complications"])));
  assert(!evidenceIsSufficient(mk(3, ["clinical_presentation", "investigations", "management", "complications"])));
  assert(!evidenceIsSufficient(mk(8, ["investigations", "management", "complications", "pathophysiology"])));
  assert(!evidenceIsSufficient(mk(8, ["clinical_presentation", "pathophysiology", "complications"])));
});

Deno.test("parseInput: a free description (auto mode) is accepted up to 400 characters", () => {
  const uid = "11111111-1111-1111-1111-111111111111";
  const ok = parseInput({ topic: "A 58-year-old smoker with chest pain when he climbs the stairs", difficulty: "intern", minutes: 15 }, uid);
  if (!("input" in ok)) throw new Error("should accept a description");
  if (ok.input.mode !== "auto") throw new Error("mode should default to auto");
  const long = parseInput({ mode: "auto", topic: "x".repeat(401), difficulty: "intern" }, uid);
  if (!("error" in long)) throw new Error("should reject > 400 chars");
  const oldTerm = parseInput({ mode: "symptom", topic: "x".repeat(81), difficulty: "intern" }, uid);
  if (!("error" in oldTerm)) throw new Error("symptom mode keeps the 80-char limit");
});
