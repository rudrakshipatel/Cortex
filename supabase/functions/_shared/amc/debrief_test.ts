// deno test supabase/functions/_shared/amc/debrief_test.ts
import { assert, assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { amcWording, debriefUser, normaliseDebrief, saidByCandidate } from "./debrief.ts";
import { normalisePass, type MarkPass } from "./marking.ts";
import { analyseTiming } from "./timing.ts";
import type { AttemptLine, Station } from "./types.ts";

const lines: AttemptLine[] = [
  { task_index: 0, speaker: "candidate", text: "Hi, I'm one of the doctors. What brings you in today?", at_second: 3, typed: false },
  { task_index: 0, speaker: "patient", text: "Headaches.", at_second: 3, typed: false },
  { task_index: 0, speaker: "candidate", text: "Do you get any weakness or numbness?", at_second: 40, typed: false },
  { task_index: 1, speaker: "candidate", text: "I think it's migraine.", at_second: 10, typed: false },
];

const final: MarkPass = normalisePass({
  domains: [
    { key: "approach", score: 6, reason: "Warm and clear." },
    { key: "history", score: 3, reason: "Missed medication history." },
    { key: "diagnosis", score: 3, reason: "Not specific." },
  ],
  key_steps: [
    { text: "Screens for focal neurological symptoms", domain: "history", observed: true, evidence: "weakness or numbness" },
    { text: "Asks about analgesic use", domain: "history", observed: false, evidence: "" },
  ],
  global_rating: 3,
}, [{ key: "approach" }, { key: "history" }, { key: "diagnosis" }]);

const guidelines = ["RACGP – Headache in general practice", "Therapeutic Guidelines – Neurology"];

Deno.test("lost points: station domains only, observed key steps never 'missed', quotes verified", () => {
  const d = normaliseDebrief({
    lost_points: [
      { domain: "history", title: "Medication history", severity: "major", kind: "not_done",
        missed: "You didn't ask about painkillers.", why: "Medication-overuse headache.", next_time: "Ask how many days a month.", evidence: "" },
      { domain: "history", title: "Screens for focal neurological symptoms", severity: "critical", kind: "not_done",
        missed: "Didn't screen for red flags.", why: "x", next_time: "y", evidence: "" },          // contradicts an observed key step
      { domain: "diagnosis", title: "Diagnostic specificity", severity: "major", kind: "inadequate",
        missed: "Said migraine, not migraine with aura.", why: "Contraception safety.", next_time: "Be specific.",
        evidence: "I think it's migraine." },
      { domain: "diagnosis", title: "Differentials", severity: "minor", kind: "not_done",
        missed: "No differentials.", why: "x", next_time: "y", evidence: "I said cluster headache" },  // never said
      { domain: "management", title: "Plan", severity: "major", missed: "x", why: "x", next_time: "x" },       // not marked here
      { domain: "approach", title: "Jargon", severity: "critical", kind: "poorly_communicated",
        missed: "Used 'paraesthesia'.", why: "x", next_time: "y", evidence: "" },                  // approach scored 6
      { domain: "history", title: "medication history!", severity: "minor", missed: "dup", why: "", next_time: "" }, // duplicate
    ],
  }, final, lines, guidelines);
  assertEquals(d.lost_points.map((p) => [p.domain, p.title, p.severity]), [
    ["approach", "Jargon", "minor"],
    ["history", "Medication history", "major"],
    ["diagnosis", "Diagnostic specificity", "major"],
    ["diagnosis", "Differentials", "minor"],
  ]);
  assertEquals(d.lost_points[2].evidence, "I think it's migraine.");
  assertEquals(d.lost_points[3].evidence, "");
});

Deno.test("a fully covered station returns no invented mistakes", () => {
  const d = normaliseDebrief({ lost_points: [], time_feedback: "Good use of time." }, final, lines, guidelines);
  assertEquals(d.lost_points, []);
  assertEquals(d.time_feedback, "Good use of time.");
});

Deno.test("Australian practice: only the station's guidelines can be cited; enums enforced", () => {
  const d = normaliseDebrief({ australian_practice: [
    { area: "patient_safety", consideration: "Red flags", expected: "Screen for secondary headache.", performance: "demonstrated",
      why: "x", improve: "Keep doing this.", source: "RACGP – Headache in general practice" },
    { area: "follow_up", consideration: "Safety-netting", expected: "Explain when to return.", performance: "nope",
      why: "x", improve: "y", source: "NICE CG150 (2012)" },                                      // not an allowed source
    { area: "astrology", consideration: "x", expected: "y" },
  ] }, final, lines, guidelines);
  assertEquals(d.australian_practice.length, 2);
  assertEquals(d.australian_practice[0].source, "RACGP – Headache in general practice");
  assertEquals(d.australian_practice[1].source, "");
  assertEquals(d.australian_practice[1].performance, "partial");
});

Deno.test("fluency: rating clamped, examples must be real quotes, null when nothing was said", () => {
  const d = normaliseDebrief({ fluency: { rating: 11, strengths: ["Clear opening"], improve: ["Fewer fillers"],
    recommendation: "Practise.", examples: [{ quote: "What brings you in today?", note: "Good open question" },
                                            { quote: "Tell me about your pain level", note: "x" }] } }, final, lines, guidelines);
  assertEquals(d.fluency!.rating, 7);
  assertEquals(d.fluency!.examples.map((e) => e.quote), ["What brings you in today?"]);
  const silent = normaliseDebrief({ fluency: { rating: 4 } }, final, [], guidelines);
  assertEquals(silent.fluency, null);
});

Deno.test("OSCE is always written as AMC", () => {
  assertEquals(amcWording("In an OSCE, examiners expect… OSCEs reward structure."), "In an AMC, examiners expect… AMC stations reward structure.");
  const d = normaliseDebrief({ time_feedback: "Typical OSCE timing." }, final, lines, guidelines);
  assertEquals(d.time_feedback, "Typical AMC timing.");
});

Deno.test("quote matching ignores punctuation and case", () => {
  assert(saidByCandidate("“do you get any weakness or numbness”", lines));
  assert(!saidByCandidate("ok", lines));
});

Deno.test("the prompt carries the final marks, the guideline list and measured timing only", () => {
  const station = { id: "s", slug: "s", title: "A woman with headaches", discipline: "medicine", main_focus: "history_taking",
    reading_seconds: 120, candidate: {}, patient: {}, examiner: {}, marking: {},
    tasks: [{ key: "t1", type: "history", label: "History", seconds: 300, instruction: "Take a history", talks_to: "patient", who_answers: "patient", on_screen: "patient" },
            { key: "t2", type: "diagnosis", label: "Diagnosis", seconds: 180, instruction: "Diagnosis", talks_to: "examiner", who_answers: "nobody", on_screen: "examiner" }],
  } as Station;
  const u = debriefUser(station, lines, final, analyseTiming(null, station.tasks, lines), guidelines);
  assert(u.includes("Asks about analgesic use"));
  assert(u.includes("- RACGP – Headache in general practice"));
  assert(u.includes("\"measured\": false"));
  assert(u.includes("not recorded"));
});
