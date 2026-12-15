// FIX 6 (2026-12-16): oxygen was judged UNSAFE because both apps' order sheet
// defaulted the route to "IV" (and sent "NEB"/"Topical" in a case the server
// didn't match). A wrong route counted as harmful and turned the patient to
// "worsening". Now: routes match case-insensitively, and a wrong route means
// "not given" — no harm, no effect, the valid routes are explained.
//
//   deno test --no-check _shared/simulator/medication_route_test.ts
import { PharmacologyEngine, normaliseRoute } from "./pharmacology.ts";
import { bootstrapPatientState } from "./runtime.ts";
import { CaseDrivenSystems, type CaseTruth } from "./deterministic.ts";
import { SimulationEngine } from "./engine.ts";
import { Orchestrator } from "./orchestrator.ts";
import { ModelRouter, defaultRoleConfig } from "./model_router.ts";

const vitals = { hr: 110, sbp: 120, dbp: 75, rr: 28, spo2: 86, tempC: 37 };
const truth: CaseTruth = {
  history: {}, examBySystem: {}, investigations: {},
  physiology: { baseline: vitals, deteriorated: vitals }, pharmacology: { rules: [] },
  correctDiagnosis: "Pneumonia",
};
const freshState = () => bootstrapPatientState("e", "c", { patient: { name: "T", age: 60, sex: "male" } }, truth);
const engine = new PharmacologyEngine();
// deno-lint-ignore no-explicit-any
const treat = (rawDrug: string, route?: string, state = freshState()) => engine.evaluate(state, truth, { rawDrug, route: route as any, freeText: rawDrug });

function assert(cond: unknown, msg: string): asserts cond { if (!cond) throw new Error(msg); }

for (const route of ["O2", "o2", "oxygen", "inhaled", undefined]) {
  Deno.test(`oxygen via ${route ?? "(no route)"} is given and safe`, () => {
    const r = treat("Oxygen", route);
    assert(r.safe && !r.harmful && !r.notGiven && r.routeOk, JSON.stringify({ safe: r.safe, harmful: r.harmful, notGiven: r.notGiven }));
    assert(r.effect.kind === "supportive", `effect ${r.effect.kind}`);
  });
}

Deno.test("oxygen with a wrong route (the old IV default) is NOT harmful — just not given", () => {
  const r = treat("Oxygen", "IV");
  assert(!r.harmful && r.safe, `harmful=${r.harmful} safe=${r.safe}`);
  assert(r.notGiven, "should be not given");
  assert(r.effect.kind === "neutral", `effect ${r.effect.kind}`);
});

Deno.test("the apps' upper-case routes match (NEB, Topical)", () => {
  const neb = treat("Salbutamol", "NEB");
  assert(neb.routeOk && neb.safe && !neb.notGiven, `NEB: routeOk=${neb.routeOk} messages=${neb.messages}`);
  assert(normaliseRoute("Topical") === "topical" && normaliseRoute("NEB") === "neb" && normaliseRoute("oral") === "PO", "normaliseRoute");
});

Deno.test("allergies are still unsafe and harmful (nothing weakened)", () => {
  const s = freshState();
  s.allergies = [{ substance: "aspirin", reaction: "anaphylaxis" }] as typeof s.allergies;
  const r = treat("Aspirin", "PO", s);
  assert(!r.safe && r.harmful && !r.notGiven, `safe=${r.safe} harmful=${r.harmful}`);
});

Deno.test("allergy + wrong route is still harmful (harm wins over not-given)", () => {
  const s = freshState();
  s.allergies = [{ substance: "aspirin", reaction: "anaphylaxis" }] as typeof s.allergies;
  const r = treat("Aspirin", "IV", s);
  assert(r.harmful && !r.notGiven, `harmful=${r.harmful} notGiven=${r.notGiven}`);
});

Deno.test("end to end: oxygen 'IV' doesn't worsen the patient, isn't charted, and explains the route", () => {
  const cfg = defaultRoleConfig(() => undefined);
  const router = new ModelRouter(cfg, { text: {}, stt: {}, tts: {} });
  const state = freshState();
  const sim = new SimulationEngine({ state, truth, systems: new CaseDrivenSystems(), router });
  const before = sim.getState().disease.trajectory;
  // Oxygen is the case's appropriate management — a wrong route must not count as giving it either.
  // deno-lint-ignore no-explicit-any
  const orch = new Orchestrator({ engine: sim, router, rubric: { appropriateManagement: ["oxygen"] } as any });
  const res = orch.treat({ rawDrug: "Oxygen", route: "IV", freeText: "Oxygen IV" });
  const after = sim.getState();
  assert(after.disease.trajectory === before, `trajectory ${before} → ${after.disease.trajectory}`);
  assert(!after.medications.some((m) => m.name === "Oxygen"), "oxygen should not be charted as given");
  assert(!after.student.errors.some((e) => e.category === "safety"), "no safety error");
  assert(/not given/i.test(res.reply ?? "") && /O2/.test(res.reply ?? ""), `reply: ${res.reply}`);
  assert(!/unsafe/i.test(res.reply ?? ""), `reply still says unsafe: ${res.reply}`);
});
