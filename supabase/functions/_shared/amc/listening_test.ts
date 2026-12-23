import { assert, assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { isListeningTask } from "./prompts.ts";
import { BUILT_IN_TASKS, type StationTask } from "./types.ts";

const task = (o: Partial<StationTask>): StationTask => ({
  key: "t2", type: "diagnosis", label: "Diagnosis & differentials", seconds: 120,
  instruction: "Explain your most likely diagnosis and the differentials to the patient.",
  talks_to: "patient", who_answers: "nobody", on_screen: "patient", ...o,
});

Deno.test("diagnosis told to the patient: the patient only listens, whatever who_answers says", () => {
  assert(isListeningTask(task({})));
  assert(isListeningTask(task({ who_answers: "patient" })));
  assertEquals(isListeningTask(task({ talks_to: "examiner", on_screen: "examiner" })), false);
  assertEquals(isListeningTask(task({ type: "counselling", who_answers: "patient" })), false);
  assertEquals(isListeningTask(task({ type: "history", who_answers: "patient" })), false);
});

Deno.test("the built-in Diagnosis task: to the patient, patient on screen, nobody replies", () => {
  assertEquals(BUILT_IN_TASKS.diagnosis, { label: "Diagnosis & differentials", talks_to: "patient", who_answers: "nobody", on_screen: "patient" });
});
