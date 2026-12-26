import { assert, assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { examinerSystem, patientSystem } from "./prompts.ts";
import type { Station, StationTask } from "./types.ts";
import { insideDirection, isQuestion, isSilent, spokenOnly, staysQuiet } from "./listen.ts";

const STATEMENT = "It started last week.";
const QUESTION = "Is it something serious?";

Deno.test("acknowledgements get no answer", () => {
  for (const s of ["Okay.", "Yeah.", "yeah", "Yeah, yeah.", "Um…", "Uh, okay.", "Hmm.", "Right, okay, so", "I see.", "Okay, got it.", "Alright", "All right."]) {
    assert(staysQuiet(s, STATEMENT), s);
  }
  assert(staysQuiet("Okay.", ""), "before the patient has spoken");
});

Deno.test("yes or no to the patient's own question is an answer", () => {
  for (const s of ["Yes.", "No.", "Yeah, sure.", "Okay."]) assertEquals(staysQuiet(s, QUESTION), false, s);
  assert(staysQuiet("Um.", QUESTION), "still thinking");
});

Deno.test("a sentence that stops part-way gets no answer", () => {
  for (const s of ["Have you noticed any...", "Do you have pain in your", "Did the cough start suddenly or", "Can you tell me -", "So I wanted to ask, um", "And do you get the", "Because."]) {
    assert(staysQuiet(s, STATEMENT), s);
  }
});

Deno.test("complete questions and statements are answered", () => {
  for (const s of ["Hey, how are you?", "Hello.", "Can you tell me how bad the cough is?", "Uh, do you take any tablets?",
    "What makes it better?", "Did your sister had any?", "Any fever", "Fever?", "Tell me more about that.", "Yeah, a cold can cause this kind of cough.",
    "No, that isn't needed today.", "Okay, so you said it comes at night. Does it wake you up?", "Right?", "Does that make sense?", "Where is the pain", "你好"]) {
    assertEquals(staysQuiet(s, STATEMENT), false, s);
  }
});

Deno.test("stage directions are never spoken or shown", () => {
  for (const s of ["*(Waiting for the candidate to ask another question)*", "*(Waiting for the candidate to finish or provide further instructions)*",
    "(waits)", "[silent]", "[silent].", "Silent.", "*waits quietly*", "", "…"]) assert(isSilent(s), s);
  assertEquals(spokenOnly("*sighs* It comes at night."), "It comes at night.");
  assertEquals(spokenOnly("I'm scared. (looks down) Is it serious?"), "I'm scared. Is it serious?");
  assertEquals(spokenOnly("Rest helps, and warm drinks."), "Rest helps, and warm drinks.");
  assertEquals(isSilent("I've been silent about it."), false);
});

Deno.test("a half stage direction is held back while streaming", () => {
  assert(insideDirection("*(Waiting. "));
  assert(insideDirection("Yes. [sil"));
  assertEquals(insideDirection("*(Waiting.)* "), false);
  assertEquals(insideDirection("It started in June. "), false);
});

Deno.test("yeah after a half-asked question lets the patient answer it", () => {
  const half = ["So can you tell me whether the cough is, like, there every day, and, uh..."];
  assertEquals(staysQuiet("Yeah.", STATEMENT, half), false);
  assert(staysQuiet("Uh...", STATEMENT, half), "still thinking");
  assert(staysQuiet("Yeah.", STATEMENT, ["Okay.", "Um..."]), "only acknowledgements so far");
});

Deno.test("a question never leaves the AI the choice to stay silent", () => {
  for (const q of ["Do you have any questions?", "Do you have any questions for me?", "Any fever? "]) assert(isQuestion(q), q);
  for (const q of ["Tell me more about that.", "Okay."]) assertEquals(isQuestion(q), false, q);
  const task = { key: "t", type: "history", label: "History", seconds: 240, instruction: "", talks_to: "patient", who_answers: "patient", on_screen: "patient" } as StationTask;
  const station = { title: "T", patient: {}, examiner: {}, tasks: [task] } as unknown as Station;
  for (const make of [patientSystem, examinerSystem]) {
    assertEquals(make(station, task, false).includes("[silent]"), false);
    assert(make(station, task, true).includes("[silent]"));
  }
  assert(patientSystem(station, task, false).includes("always answer it aloud"));
});
