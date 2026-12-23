// deno test supabase/functions/_shared/amc/marking_test.ts
import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { applyHardRules, choosePass, needsThirdPass, normalisePass, timeUsedPerTask, type MarkPass } from "./marking.ts";

const domains = [{ key: "approach" }, { key: "history" }, { key: "diagnosis" }];

function pass(scores: number[], global: number, opts: Partial<MarkPass> = {}): MarkPass {
  return {
    ...normalisePass({
      domains: domains.map((d, i) => ({ key: d.key, score: scores[i], reason: "" })),
      global_rating: global,
      key_steps: [{ text: "a", observed: true }, { text: "b", observed: true }],
    }, domains),
    ...opts,
  };
}

Deno.test("normalise clamps scores and keeps station domain order", () => {
  const p = normalisePass({ domains: [{ key: "history", score: 9 }, { key: "x", score: 3 }], global_rating: 0 }, domains);
  assertEquals(p.domains.map((d) => d.key), ["approach", "history", "diagnosis"]);
  assertEquals(p.domains.map((d) => d.score), [0, 7, 0]);
  assertEquals(p.global_rating, 1);
});

Deno.test("unsafe always fails", () => {
  const p = applyHardRules(pass([5, 6, 6], 6, { unsafe: { flag: true, reason: "x" } }), "history_taking");
  assertEquals(p.global_rating, 3);
});

Deno.test("two key steps missed caps the global at 3", () => {
  const base = pass([5, 5, 5], 5);
  base.key_steps = [{ text: "a", domain: "history", observed: false, evidence: "" },
                    { text: "b", domain: "history", observed: false, evidence: "" }];
  assertEquals(applyHardRules(base, "history_taking").global_rating, 3);
});

Deno.test("core domain at 1–2 caps the global at 2", () => {
  assertEquals(applyHardRules(pass([5, 2, 5], 4), "history_taking").global_rating, 2);
});

Deno.test("core task not attempted fails", () => {
  assertEquals(applyHardRules(pass([5, 0, 5], 4), "history_taking").global_rating, 3);
});

Deno.test("approach can't lift the global far above the core domain", () => {
  assertEquals(applyHardRules(pass([7, 4, 4], 7), "history_taking").global_rating, 5);
});

Deno.test("calibration-style passes are left alone", () => {
  assertEquals(applyHardRules(pass([4, 4, 4], 4), "history_taking").global_rating, 4);
  assertEquals(applyHardRules(pass([5, 5, 5], 4), "history_taking").global_rating, 4);
});

Deno.test("combine: stricter of two, middle of three", () => {
  const a = pass([4, 4, 4], 4), b = pass([5, 5, 5], 5), c = pass([2, 2, 2], 2);
  assertEquals(needsThirdPass(a, b), false);
  assertEquals(choosePass([a, b]).global_rating, 4);
  assertEquals(needsThirdPass(b, c), true);
  assertEquals(choosePass([b, c, a]).global_rating, 4);
});

Deno.test("time used per task", () => {
  const t = timeUsedPerTask([
    { task_index: 0, speaker: "candidate", text: "hi", at_second: 3, typed: false },
    { task_index: 0, speaker: "patient", text: "hi", at_second: 5, typed: false },
    { task_index: 0, speaker: "candidate", text: "ok", at_second: 100, typed: false },
  ], 2);
  assertEquals(t, { 0: 102, 1: 0 });
});
