import { assert, assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { normaliseStem, taskType } from "./stem.ts";

const total = (ts: { seconds: number }[]) => ts.reduce((s, t) => s + t.seconds, 0);

Deno.test("usual times: history 4, exam 2, diagnosis 2 = 8:00", () => {
  const r = normaliseStem({ scenario: "You are a GP. Ms Smith, 34, presents with headaches.", discipline: "medicine", main_focus: "history_taking",
    tasks: [{ type: "history", instruction: "Take a focused history." },
            { type: "ask_examiner", instruction: "Ask the examiner for the physical examination findings." },
            { type: "diagnosis", instruction: "Tell the examiner your diagnosis and differentials." }] });
  assertEquals(r.tasks.map((t) => [t.type, t.seconds]), [["history", 240], ["ask_examiner", 120], ["diagnosis", 120]]);
  assertEquals(total(r.tasks), 480);
  assert(r.notes.some((n) => n.includes("usual")));
});

Deno.test("times printed on the page win", () => {
  const r = normaliseStem({ scenario: "x", tasks: [
    { type: "history", instruction: "History", minutes: 3 },
    { type: "counselling", instruction: "Counsel the patient", minutes: 5 }] });
  assertEquals(r.tasks.map((t) => t.seconds), [180, 300]);
  assertEquals(r.notes.length, 0);
});

Deno.test("times that don't add to 8:00 are fitted and flagged", () => {
  const short = normaliseStem({ scenario: "x", tasks: [{ type: "diagnosis", instruction: "dx" }, { type: "management", instruction: "plan" }] });
  assertEquals(total(short.tasks), 480);
  assert(short.notes.some((n) => n.includes("adjusted")));
  const long = normaliseStem({ scenario: "x", tasks: [
    { type: "history", instruction: "h" }, { type: "describe_exam", instruction: "e" },
    { type: "diagnosis", instruction: "d" }, { type: "management", instruction: "m" }] });
  assertEquals(total(long.tasks), 480);
  assert(long.tasks.every((t) => t.seconds >= 60));
});

Deno.test("unknown task types map by their wording; admin's own types are kept", () => {
  assertEquals(taskType("interpret", "Interpret the ECG for the examiner"), "explain_investigation");
  assertEquals(taskType("", "Outline your management"), "management");
  assertEquals(taskType("", "Explain the condition to the patient"), "counselling");
  assertEquals(taskType("breaking_news", "Break the news", [{ key: "breaking_news", label: "Breaking bad news" }]), "breaking_news");
});

Deno.test("bad discipline / focus are dropped, never more than 6 tasks", () => {
  const r = normaliseStem({ scenario: "x", discipline: "cardiology", main_focus: "osce",
    tasks: Array.from({ length: 9 }, () => ({ type: "diagnosis", instruction: "d", minutes: 1 })) });
  assertEquals(r.discipline, null);
  assertEquals(r.main_focus, null);
  assertEquals(r.tasks.length, 6);
});
