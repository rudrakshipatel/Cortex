import { assert, assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { basisOf, buildEvidence, domainOrder, markedNewestFirst, normalisePlan, type MarkedAttempt } from "./insights.ts";

const at = (i: number, domains: [string, number][], extra: Record<string, unknown> = {}): MarkedAttempt => ({
  id: `a${i}`, started_at: `2026-12-${String(i).padStart(2, "0")}T10:00:00Z`,
  ended_at: `2026-12-${String(i).padStart(2, "0")}T10:20:00Z`, global_rating: 3,
  result: {
    station: { title: `Station ${i}` },
    domains: domains.map(([key, score]) => ({ key, name: key, score, reason: `${key} reason ${i}` })),
    key_steps: [{ text: `Asked meds ${i}`, domain: "history", observed: false }, { text: `Greeted ${i}`, domain: "approach", observed: true }],
    ...extra,
  },
});

Deno.test("newest first, unmarked dropped", () => {
  const xs = markedNewestFirst([at(1, []), at(3, []), { ...at(2, []), global_rating: null }]);
  assertEquals(xs.map((a) => a.id), ["a3", "a1"]);
});

Deno.test("basis changes when a station is added", async () => {
  const a = await basisOf([at(1, []), at(2, [])]);
  const b = await basisOf([at(1, []), at(2, []), at(3, [])]);
  assert(a !== b);
  assertEquals(a, await basisOf([at(2, []), at(1, [])]));
});

Deno.test("domain order: approach first, registry order, unknown after its neighbour", () => {
  assertEquals(domainOrder(["diagnosis", "history", "approach"], []), ["approach", "history", "diagnosis"]);
  assertEquals(domainOrder(["diagnosis", "patient_safety", "history"], [["history", "patient_safety", "diagnosis"]]),
    ["history", "patient_safety", "diagnosis"]);
  assertEquals(domainOrder(["new_thing", "approach"], [["new_thing", "approach"]]), ["approach", "new_thing"]);
  assertEquals(domainOrder(["diagnosis", "zeta", "history"], [["zeta", "diagnosis"]]), ["history", "zeta", "diagnosis"]);
});

Deno.test("evidence: only stations that marked the domain; labels newest first", () => {
  const ev = buildEvidence(markedNewestFirst([at(1, [["approach", 4], ["history", 3]]), at(2, [["approach", 5], ["management", 2]])]));
  assertEquals(ev.domains.map((d) => d.key), ["approach", "history", "management"]);
  const hist = ev.domains.find((d) => d.key === "history")!;
  assertEquals(hist.entries.map((e) => e.label), ["S2"]);   // a1 is the 2nd newest
  assertEquals(hist.entries[0].missed, ["Asked meds 1"]);
  assertEquals(ev.domains[0].entries[0].done, ["Greeted 2"]);
});

Deno.test("normalise: drops uncited / wrong-domain stations, counts recurring itself", () => {
  const atts = markedNewestFirst([1, 2, 3, 4].map((i) => at(i, [["approach", 5], ["history", 3]])));
  const ev = buildEvidence(atts);
  const plan = normalisePlan({ domains: [
    { key: "history", overview: "OSCE history was patchy.", strengths: [{ text: "x", stations: ["S9"] }],
      improve: [{ title: "Medication history", detail: "d", why: "w", how: "h", stations: ["S1", "S2"] },
                { title: "Ghost", detail: "", why: "", how: "", stations: [] }],
      recurring: [{ text: "Meds missed", stations: ["S1", "S2", "S2", "S3", "S99"] }, { text: "Once", stations: ["S1"] }],
      strategy: ["Practise SOCRATES"], practice_topics: ["Chest pain history"] },
    { key: "made_up", overview: "nope" },
  ] }, ev);
  assertEquals(plan.domains.map((d) => d.key), ["history"]);
  const h = plan.domains[0];
  assertEquals(h.overview, "AMC history was patchy.");
  assertEquals(h.strengths.length, 0);
  assertEquals(h.improve.map((i) => i.title), ["Medication history"]);
  assertEquals(h.recurring, [{ text: "Meds missed", count: 3, stations: ["S1", "S2", "S3"] }]);
});

Deno.test("normalise: a strength needs positive evidence, a weakness negative evidence", () => {
  const atts = markedNewestFirst([1, 2, 3].map((i) => at(i, [["diagnosis", 6]])));
  const ev = buildEvidence(atts);   // diagnosis: 6, no missed steps, no lost points → nothing negative
  const plan = normalisePlan({ domains: [{ key: "diagnosis", overview: "o",
    strengths: [{ text: "Accurate diagnosis", stations: ["S1"] }],
    improve: [{ title: "Differentials", detail: "d", why: "w", how: "h", stations: ["S1"] }],
    recurring: [{ text: "Missed differentials", stations: ["S1", "S2"] }] }] }, ev);
  assertEquals(plan.domains[0].strengths.length, 1);
  assertEquals(plan.domains[0].improve.length, 0);
  assertEquals(plan.domains[0].recurring.length, 0);
});

Deno.test("normalise: old-only weaknesses are dropped once a domain has 6+ stations", () => {
  const atts = markedNewestFirst([1, 2, 3, 4, 5, 6, 7].map((i) => at(i, [["history", i <= 2 ? 2 : 4]])));
  const ev = buildEvidence(atts);   // S6, S7 are the two oldest (scored 2)
  const plan = normalisePlan({ domains: [{ key: "history", overview: "o",
    improve: [{ title: "Old problem", detail: "d", why: "w", how: "h", stations: ["S6", "S7"] },
              { title: "Current problem", detail: "d", why: "w", how: "h", stations: ["S1", "S7"] }],
    recurring: [{ text: "Old", stations: ["S6", "S7"] }] }] }, ev);
  assertEquals(plan.domains[0].improve.map((i) => i.title), ["Current problem"]);
  assertEquals(plan.domains[0].recurring.length, 0);
});

Deno.test("normalise: early read (under 3 stations) lists no recurring mistakes", () => {
  const ev = buildEvidence(markedNewestFirst([1, 2].map((i) => at(i, [["history", 2]]))));
  const plan = normalisePlan({ domains: [{ key: "history", overview: "o", recurring: [{ text: "r", stations: ["S1", "S2"] }] }] }, ev);
  assertEquals(plan.domains[0].recurring.length, 0);
});

Deno.test("approach carries safety + communication and unsafe flags; nothing about time", () => {
  const a = at(1, [["approach", 3]], {
    unsafe: { flag: true, reason: "Discharged a thunderclap headache" },
    debrief: { australian_practice: [
      { area: "patient_safety", consideration: "Safety-netting", performance: "not_demonstrated" },
      { area: "follow_up", consideration: "GP letter", performance: "partial" },
    ], fluency: { rating: 2 } },
  });
  const ev = buildEvidence([a]);
  const e = ev.domains[0].entries[0];
  assertEquals(e.unsafe, "Discharged a thunderclap headache");
  assertEquals(e.safety?.map((s) => s.area), ["patient safety"]);
  assert(!JSON.stringify(ev).includes("fluency"));
});

Deno.test("safety, communication and time are never their own domains", () => {
  const ev = buildEvidence([{ id: "a", result: { domains: [
    { key: "approach", score: 5 }, { key: "patient_safety", score: 3 }, { key: "time_management", score: 2 },
    { key: "communication_cultural_safety", score: 4 }, { key: "history", score: 4 },
  ] } } as never]);
  assertEquals(ev.domains.map((d) => d.key), ["approach", "history"]);
});
