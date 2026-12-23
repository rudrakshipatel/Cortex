// deno test supabase/functions/_shared/amc/timing_test.ts
import { assert, assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { analyseTiming, countRepeats, sanitiseTelemetry, speechMetrics, type Telemetry } from "./timing.ts";
import type { AttemptLine, StationTask } from "./types.ts";

const task = (type: string, label: string, seconds: number, who = "patient"): StationTask => ({
  key: type, type, label, seconds, instruction: "", talks_to: who === "nobody" ? "examiner" : "patient",
  who_answers: who as StationTask["who_answers"], on_screen: "patient",
});
const c = (task_index: number, text: string, typed = false): AttemptLine => ({ task_index, speaker: "candidate", text, at_second: 0, typed });
const r = (task_index: number, text: string): AttemptLine => ({ task_index, speaker: "patient", text, at_second: 0, typed: false });

Deno.test("history + diagnosis station: time per part, pauses classified, bell silence counted", () => {
  const tasks = [task("history", "History", 300), task("diagnosis", "Diagnosis & differentials", 180, "nobody")];
  const lines = [
    c(0, "Hi, I'm Dr Lee. What brings you in today?"), r(0, "Headaches."),
    c(0, "Um, how often do they happen?"), r(0, "Twice a week."),
    c(0, "Do you take any painkillers?"), r(0, "Paracetamol."),
    c(1, "My most likely diagnosis is migraine with aura."),
    c(1, "Differentials include tension-type headache."),
  ];
  const tele: Telemetry = { v: 1, parts: [
    { i: 0, allotted: 300, used: 300, ended: "time", ev: [
      { k: "c", s: 6, e: 9.5 }, { k: "r", s: 9.5, e: 11 },
      { k: "c", s: 13, e: 15 }, { k: "r", s: 15, e: 16.2 },          // 1.8 s gap: natural
      { k: "c", s: 30.2, e: 32 }, { k: "r", s: 32, e: 33 },          // 14 s gap: unproductive
    ] },
    { i: 1, allotted: 180, used: 95.5, ended: "finish", ev: [
      { k: "c", s: 12, e: 16 },                                       // 12 s opening: planning
      { k: "c", s: 23, e: 26 },                                       // 7 s: thinking
    ] },
  ] };
  const a = analyseTiming(sanitiseTelemetry(tele, tasks), tasks, lines);
  assertEquals(a.measured, true);
  assertEquals(a.parts[0].unproductive, 281);                       // 14 + 267 s silent until the bell
  assertEquals(a.parts[0].thinking, 6);                             // 6 s planning before the first question
  assertEquals(a.parts[1].thinking, 19);                            // 12 opening + 7
  assertEquals(a.parts[1].unused, 84.5);
  assertEquals(a.pauses.map((p) => [p.kind, p.class, p.seconds]), [
    ["after_reply", "unproductive", 14], ["end", "unproductive", 267], ["between_statements", "thinking", 7],
  ]);
  assertEquals(a.pauses[0].before, "Do you take any painkillers?");
  assertEquals(a.total_used, 395.5);
  assertEquals(a.limits, ["Too little was spoken (with a detected start) to measure a speaking rate."]);
});

Deno.test("examiner station with typed questions: typing time isn't speech, no fabricated rate", () => {
  const tasks = [task("ask_examiner", "Ask examiner", 240, "examiner")];
  const lines = [c(0, "Pulse and blood pressure please", true), { ...r(0, "Pulse 80, BP 120/80."), speaker: "examiner" as const }];
  const tele = { v: 1, parts: [{ i: 0, allotted: 240, used: 60, ended: "next", ev: [
    { k: "c", s: 2, e: 9, typed: true }, { k: "r", s: 9, e: 12 } ] }] };
  const a = analyseTiming(sanitiseTelemetry(tele, tasks), tasks, lines);
  assertEquals(a.parts[0].typing, 7);
  assertEquals(a.parts[0].speaking, 0);
  assertEquals(a.speech.wpm, null);
  assertEquals(a.speech.typed_lines, 1);
  assertEquals(a.pauses.length, 0);
});

Deno.test("no telemetry: says so, never invents durations", () => {
  const tasks = [task("history", "History", 480)];
  const a = analyseTiming(null, tasks, [c(0, "Hello")]);
  assertEquals(a.measured, false);
  assertEquals(a.total_used, null);
  assertEquals(a.parts[0].used, null);
  assert(a.limits[0].includes("wasn't recorded"));
});

Deno.test("an undetected speech start is reported, not guessed", () => {
  const tasks = [task("counselling", "Counselling", 240)];
  const tele = { v: 1, parts: [{ i: 0, allotted: 240, used: 240, ended: "time", ev: [
    { k: "c", s: null, e: 20 }, { k: "r", s: 20, e: 25 }, { k: "c", s: 27, e: 40 } ] }] };
  const a = analyseTiming(sanitiseTelemetry(tele, tasks), tasks, [c(0, "Hi"), r(0, "Hi"), c(0, "So the results show…")]);
  assert(a.limits.some((l) => l.includes("wasn't detected")));
  assertEquals(a.parts[0].speaking, 13);
});

Deno.test("sanitise drops bad parts, clamps to the allotted time, keeps start ≤ end", () => {
  const tasks = [task("history", "History", 120)];
  const t = sanitiseTelemetry({ parts: [
    { i: 0, used: 999, ended: "time", ev: [{ k: "c", s: 50, e: 40 }, { k: "x", e: 3 }, { k: "c", s: -5, e: 500 }] },
    { i: 7, used: 10, ev: [] }, "junk",
  ] }, tasks)!;
  assertEquals(t.parts.length, 1);
  assertEquals(t.parts[0].used, 120);
  assertEquals(t.parts[0].ev, [{ k: "c", s: 0, e: 120 }, { k: "c", s: null, e: 40 }]);
  assertEquals(sanitiseTelemetry("nope", tasks), null);
});

Deno.test("fillers, repeats and speaking rate from the transcript", () => {
  const lines = [
    c(0, "Um, so, do you you know have any, like, pain? Uh, I mean, where is it?"),
    c(0, "Do you know if anyone in the family has migraines?"),   // "do you know" is not a filler
    c(0, "Do you do you take the the pill?"),
    c(0, "Very very well, thank you."),
    c(0, "typed um text", true),                                   // typed: excluded from speech indicators
  ];
  const m = speechMetrics(lines, [{ words: 60, seconds: 30 }]);
  assertEquals(m.fillers.count, 5);                                 // um, you know, like, uh, I mean
  assertEquals(m.repeats, 3);                                       // "you you", "do you do you", "the the"
  assertEquals(m.voice_lines, 4);
  assertEquals(m.typed_lines, 1);
  assertEquals(m.wpm, 120);
  assertEquals(countRepeats("no no, it's fine"), 0);
});
