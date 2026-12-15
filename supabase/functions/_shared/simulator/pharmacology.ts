// =============================================================================
// Cortex — Pharmacology Engine
//
// A structured medication database + a DETERMINISTIC evaluation pipeline. When a
// student gives a drug, the engine validates it, checks the dose/route, allergies,
// contraindications and interactions, and returns the ACTUAL physiological effect
// from validated data — never from an LLM. A low-cost model (Model Router role
// `nlu`) may only INTERPRET a free-text request ("give him some IV fluids") into a
// structured order; it can never invent a dose or a consequence.
// =============================================================================

import type { PatientState, VitalSigns } from "./patient_state.ts";
import type { PhysiologyEffect } from "./physiology.ts";
import type { CaseTruth } from "./deterministic.ts";
import type { ModelRequest } from "./model_router.ts";

export type Route = "IV" | "IM" | "PO" | "SC" | "SL" | "PR" | "neb" | "inhaled" | "topical" | "IO" | "O2";

export interface DoseSpec {
  route: Route;
  low?: number;         // typical adult low end
  high?: number;        // typical adult high end
  unit?: string;        // e.g. "mg", "mcg", "mL", "L/min"
  text: string;         // human-readable standard, e.g. "300 mg PO once"
}

/** The deterministic effect a drug exerts when correctly indicated + given. */
export interface TreatmentEffect extends PhysiologyEffect {
  kind: "curative" | "supportive" | "symptomatic" | "harmful" | "neutral";
  targetsDiseaseId?: string;   // curative only when it matches the case disease
  note?: string;
}

export interface MedicationSpec {
  id: string;                  // canonical id, e.g. "aspirin"
  generic: string;
  drugClass: string;
  aliases: string[];
  routes: Route[];
  doses: DoseSpec[];
  indications: string[];
  contraindications: string[]; // flags matched against state.contraindications / disease
  allergyCrossReactivity: string[]; // e.g. penicillin → cephalosporin
  interactions: string[];      // interacting drug ids / classes
  onsetMin: number;
  durationMin: number;
  adverseEffects: string[];
  expectedEffect: TreatmentEffect;
}

// ---- The medication database (extend per need; cases may add overrides) -----

export const MEDICATION_DATABASE: MedicationSpec[] = [
  {
    id: "aspirin", generic: "Aspirin", drugClass: "antiplatelet", aliases: ["asa", "acetylsalicylic acid", "aspirin"],
    routes: ["PO"], doses: [{ route: "PO", low: 150, high: 300, unit: "mg", text: "300 mg PO once (loading)" }],
    indications: ["acute coronary syndrome", "ischaemic stroke"],
    contraindications: ["active GI bleed", "aspirin allergy"], allergyCrossReactivity: ["nsaid"],
    interactions: ["warfarin", "anticoagulant"], onsetMin: 20, durationMin: 240,
    adverseEffects: ["GI irritation", "bleeding"],
    expectedEffect: { kind: "curative", trajectory: "improving", targetsDiseaseId: "acs", note: "Antiplatelet in ACS" },
  },
  {
    id: "gtn", generic: "Glyceryl trinitrate", drugClass: "nitrate", aliases: ["gtn", "nitroglycerin", "nitrate", "ntg"],
    routes: ["SL", "IV"], doses: [{ route: "SL", low: 400, high: 800, unit: "mcg", text: "400–800 mcg SL" }],
    indications: ["angina", "acute coronary syndrome", "pulmonary oedema"],
    contraindications: ["hypotension", "right ventricular infarct", "sildenafil use"], allergyCrossReactivity: [],
    interactions: ["sildenafil", "pde5 inhibitor"], onsetMin: 3, durationMin: 30,
    adverseEffects: ["headache", "hypotension"],
    expectedEffect: { kind: "symptomatic", vitalsDelta: { painScore: -3, sbp: -10 }, note: "Relieves ischaemic chest pain" },
  },
  {
    id: "morphine", generic: "Morphine", drugClass: "opioid", aliases: ["morphine", "opioid analgesia"],
    routes: ["IV", "IM", "SC"], doses: [{ route: "IV", low: 2, high: 10, unit: "mg", text: "2–10 mg IV titrated" }],
    indications: ["severe pain"], contraindications: ["respiratory depression", "opioid allergy"], allergyCrossReactivity: ["opioid"],
    interactions: ["benzodiazepine", "cns depressant"], onsetMin: 5, durationMin: 180,
    adverseEffects: ["respiratory depression", "hypotension", "nausea"],
    expectedEffect: { kind: "symptomatic", vitalsDelta: { painScore: -4, rr: -2 }, note: "Analgesia" },
  },
  {
    id: "oxygen", generic: "Oxygen", drugClass: "medical gas", aliases: ["o2", "oxygen", "supplemental oxygen"],
    routes: ["O2", "inhaled"], doses: [{ route: "O2", low: 2, high: 15, unit: "L/min", text: "Titrate to SpO₂ target" }],
    indications: ["hypoxaemia"], contraindications: [], allergyCrossReactivity: [],
    interactions: [], onsetMin: 1, durationMin: 60, adverseEffects: ["CO₂ retention in COPD if uncontrolled"],
    expectedEffect: { kind: "supportive", vitalsDelta: { spo2: 4 }, note: "Corrects hypoxaemia" },
  },
  {
    id: "iv_fluids", generic: "IV crystalloid", drugClass: "fluid", aliases: ["iv fluids", "fluids", "saline", "hartmann", "crystalloid", "fluid bolus"],
    routes: ["IV"], doses: [{ route: "IV", low: 250, high: 1000, unit: "mL", text: "250–1000 mL IV bolus" }],
    indications: ["hypovolaemia", "sepsis", "hypotension"], contraindications: ["fluid overload", "pulmonary oedema"], allergyCrossReactivity: [],
    interactions: [], onsetMin: 5, durationMin: 60, adverseEffects: ["fluid overload if excessive"],
    expectedEffect: { kind: "supportive", trajectory: "improving", vitalsDelta: { sbp: 12, hr: -8 }, note: "Restores circulating volume" },
  },
  {
    id: "adrenaline", generic: "Adrenaline", drugClass: "vasopressor", aliases: ["adrenaline", "epinephrine", "epi"],
    routes: ["IM", "IV", "IO"], doses: [{ route: "IM", low: 500, high: 500, unit: "mcg", text: "500 mcg IM (anaphylaxis)" }],
    indications: ["anaphylaxis", "cardiac arrest"], contraindications: [], allergyCrossReactivity: [],
    interactions: ["beta blocker"], onsetMin: 1, durationMin: 20, adverseEffects: ["tachycardia", "hypertension"],
    expectedEffect: { kind: "curative", trajectory: "improving", targetsDiseaseId: "anaphylaxis", vitalsDelta: { sbp: 20 }, note: "First-line in anaphylaxis" },
  },
  {
    id: "naloxone", generic: "Naloxone", drugClass: "opioid antagonist", aliases: ["naloxone", "narcan"],
    routes: ["IV", "IM"], doses: [{ route: "IV", low: 400, high: 400, unit: "mcg", text: "400 mcg IV, titrate" }],
    indications: ["opioid overdose"], contraindications: [], allergyCrossReactivity: [],
    interactions: [], onsetMin: 2, durationMin: 60, adverseEffects: ["acute withdrawal"],
    expectedEffect: { kind: "curative", trajectory: "improving", targetsDiseaseId: "opioid_overdose", vitalsDelta: { rr: 6, gcs: 4 }, note: "Reverses opioid toxicity" },
  },
  {
    id: "ceftriaxone", generic: "Ceftriaxone", drugClass: "cephalosporin", aliases: ["ceftriaxone", "iv antibiotics", "broad spectrum antibiotic"],
    routes: ["IV", "IM"], doses: [{ route: "IV", low: 1000, high: 2000, unit: "mg", text: "2 g IV once daily" }],
    indications: ["sepsis", "meningitis", "pneumonia"], contraindications: ["cephalosporin allergy"], allergyCrossReactivity: ["penicillin", "beta-lactam"],
    interactions: ["calcium (neonates)"], onsetMin: 30, durationMin: 1440, adverseEffects: ["rash", "diarrhoea"],
    expectedEffect: { kind: "curative", trajectory: "improving", targetsDiseaseId: "sepsis", note: "Empirical antibiotic in sepsis" },
  },
  {
    id: "salbutamol", generic: "Salbutamol", drugClass: "beta-2 agonist", aliases: ["salbutamol", "albuterol", "ventolin", "nebuliser", "neb"],
    routes: ["neb", "inhaled"], doses: [{ route: "neb", low: 2.5, high: 5, unit: "mg", text: "5 mg nebulised" }],
    indications: ["asthma", "COPD exacerbation"], contraindications: [], allergyCrossReactivity: [],
    interactions: ["beta blocker"], onsetMin: 5, durationMin: 240, adverseEffects: ["tremor", "tachycardia", "hypokalaemia"],
    expectedEffect: { kind: "supportive", trajectory: "improving", vitalsDelta: { spo2: 3, hr: 6 }, note: "Bronchodilation" },
  },
  {
    id: "hydrocortisone", generic: "Hydrocortisone", drugClass: "corticosteroid", aliases: ["hydrocortisone", "steroid", "corticosteroid"],
    routes: ["IV", "IM"], doses: [{ route: "IV", low: 100, high: 200, unit: "mg", text: "100–200 mg IV" }],
    indications: ["anaphylaxis", "asthma", "adrenal crisis"], contraindications: [], allergyCrossReactivity: [],
    interactions: [], onsetMin: 60, durationMin: 480, adverseEffects: ["hyperglycaemia"],
    expectedEffect: { kind: "supportive", note: "Adjunct anti-inflammatory" },
  },
  {
    id: "paracetamol", generic: "Paracetamol", drugClass: "analgesic", aliases: ["paracetamol", "acetaminophen", "tylenol"],
    routes: ["PO", "IV"], doses: [{ route: "PO", low: 500, high: 1000, unit: "mg", text: "1 g PO/IV QDS" }],
    indications: ["pain", "fever"], contraindications: ["severe hepatic impairment"], allergyCrossReactivity: [],
    interactions: [], onsetMin: 30, durationMin: 360, adverseEffects: ["hepatotoxicity in overdose"],
    expectedEffect: { kind: "symptomatic", vitalsDelta: { painScore: -2, tempC: -0.5 }, note: "Analgesia/antipyretic" },
  },
  {
    id: "furosemide", generic: "Furosemide", drugClass: "loop diuretic", aliases: ["furosemide", "frusemide", "lasix", "diuretic"],
    routes: ["IV", "PO"], doses: [{ route: "IV", low: 20, high: 80, unit: "mg", text: "40 mg IV" }],
    indications: ["pulmonary oedema", "fluid overload"], contraindications: ["hypovolaemia", "anuria"], allergyCrossReactivity: ["sulfonamide"],
    interactions: ["gentamicin", "digoxin"], onsetMin: 5, durationMin: 360, adverseEffects: ["hypokalaemia", "hypotension"],
    expectedEffect: { kind: "supportive", trajectory: "improving", vitalsDelta: { rr: -3, spo2: 3 }, note: "Offloads fluid" },
  },
];

const MED_INDEX: Record<string, MedicationSpec> = Object.fromEntries(MEDICATION_DATABASE.map((m) => [m.id, m]));

export function lookupMedication(idOrName: string): MedicationSpec | undefined {
  const t = idOrName.trim().toLowerCase();
  return MED_INDEX[t] ?? MEDICATION_DATABASE.find((m) =>
    m.generic.toLowerCase() === t || m.aliases.some((a) => t === a || t.includes(a)));
}

// ---- Structured order (from a parsed request) ------------------------------

export interface MedicationOrder {
  rawDrug: string;
  drugId?: string;
  doseValue?: number;
  doseUnit?: string;
  route?: Route;
  freeText: string;
}

// ---- Evaluation (the deterministic 8-step pipeline, steps 1–6) -------------

export interface MedicationEvaluation {
  recognised: boolean;
  spec?: MedicationSpec;
  order: MedicationOrder;
  doseAssessment: "ok" | "low" | "high" | "unknown" | "wrong_route";
  routeOk: boolean;
  contraindications: string[];
  allergyConflicts: string[];
  interactions: string[];
  /** The ACTUAL deterministic effect (downgraded to harmful if unsafe). */
  effect: TreatmentEffect;
  harmful: boolean;
  safe: boolean;
  /** The drug can't be given by the chosen route, so it was NOT given: no
   *  effect, no harm — the student is told the valid routes. (Before
   *  2026-12-16 a wrong route counted as harmful, so oxygen sent with the order
   *  sheet's default "IV" made the patient worse.) */
  notGiven: boolean;
  messages: string[];
}

export class PharmacologyEngine {
  /** Steps 1–6. Steps 7–8 (update Patient State, record event) are the
   *  Simulation Engine's job. Purely deterministic — no LLM. */
  evaluate(state: PatientState, truth: CaseTruth, order: MedicationOrder): MedicationEvaluation {
    const messages: string[] = [];
    const spec = order.drugId ? lookupMedication(order.drugId) : lookupMedication(order.rawDrug);

    // 1) Validate medication.
    if (!spec) {
      return {
        recognised: false, order, doseAssessment: "unknown", routeOk: false,
        contraindications: [], allergyConflicts: [], interactions: [],
        effect: { kind: "neutral" }, harmful: false, safe: false, notGiven: false,
        messages: [`Unrecognised medication: "${order.rawDrug}".`],
      };
    }

    // 2) Validate dose + route. Routes compare case-insensitively ("NEB" from
    // the apps = "neb"); an unknown route word is kept as typed.
    const route = normaliseRoute(order.route);
    order = route === order.route ? order : { ...order, route };
    const routeOk = !route || spec.routes.includes(route);
    if (!routeOk) messages.push(`${spec.generic} is not given by ${order.route}. Routes: ${spec.routes.join(", ")}.`);
    const doseAssessment = assessDose(spec, order, routeOk);
    if (doseAssessment === "low") messages.push(`Dose looks low for ${spec.generic}.`);
    if (doseAssessment === "high") messages.push(`Dose looks high for ${spec.generic}.`);

    // 3) Contraindications (case-specific flags + disease).
    const caseContra = (truth.pharmacology.contraindications?.[spec.id] ?? []);
    const contraindications = [...spec.contraindications, ...caseContra].filter((flag) =>
      state.contraindications.some((c) => norm(c.drugOrClass) === norm(flag) || norm(c.reason).includes(norm(flag))));

    // 4) Allergies (drug + class + cross-reactivity).
    const allergyConflicts = state.allergies
      .filter((a) => {
        const s = norm(a.substance);
        return s === norm(spec.id) || s === norm(spec.generic) || s === norm(spec.drugClass) ||
          spec.allergyCrossReactivity.some((x) => norm(x) === s) || spec.aliases.some((al) => norm(al) === s);
      })
      .map((a) => a.substance);

    // 5) Major interactions (against current meds).
    const interactions = state.medications
      .filter((m) => spec.interactions.some((x) => norm(x) === norm(m.name) || (m.drugClass && norm(x) === norm(m.drugClass))))
      .map((m) => m.name);

    // 6) Decide the actual effect. A wrong route is a prescribing slip, not
    // harm: the drug simply isn't given (see `notGiven`).
    const unsafe = contraindications.length > 0 || allergyConflicts.length > 0;
    const notGiven = !unsafe && !routeOk;
    const caseEffect = truth.pharmacology.effects?.[spec.id];
    const baseEffect: TreatmentEffect = caseEffect ?? spec.expectedEffect;

    // Curative only counts when the drug targets THIS case's disease.
    const targetId = baseEffect.targetsDiseaseId;
    const curativeMatch = !targetId || targetId === state.disease.id || targetId === truth.pharmacology.targetDiseaseId;

    let effect: TreatmentEffect;
    if (unsafe) {
      effect = { kind: "harmful", note: allergyConflicts.length ? "Allergic reaction" : "Contraindicated" };
    } else if (notGiven) {
      effect = { kind: "neutral", note: "Not given — wrong route" };
    } else if (baseEffect.kind === "curative" && !curativeMatch) {
      // Right validation, wrong drug for this disease → not curative, just neutral/supportive.
      effect = { ...baseEffect, kind: "neutral", trajectory: undefined };
    } else {
      effect = baseEffect;
    }

    const harmful = effect.kind === "harmful";
    return {
      recognised: true, spec, order, doseAssessment, routeOk,
      contraindications, allergyConflicts, interactions, effect, harmful,
      safe: !unsafe, notGiven, messages,
    };
  }
}

function assessDose(spec: MedicationSpec, order: MedicationOrder, routeOk: boolean): MedicationEvaluation["doseAssessment"] {
  if (!routeOk) return "wrong_route";
  if (order.doseValue === undefined) return "unknown";
  const ds = spec.doses.find((d) => !order.route || d.route === order.route) ?? spec.doses[0];
  if (!ds || ds.low === undefined || ds.high === undefined) return "unknown";
  if (order.doseValue < ds.low) return "low";
  if (order.doseValue > ds.high) return "high";
  return "ok";
}

// ---- NL interpretation (deterministic first; `nlu` model only as fallback) --

const ROUTE_WORDS: Record<string, Route> = {
  iv: "IV", intravenous: "IV", im: "IM", intramuscular: "IM", po: "PO", oral: "PO", "by mouth": "PO",
  sc: "SC", subcut: "SC", sl: "SL", sublingual: "SL", pr: "PR", neb: "neb", nebulised: "neb", nebulized: "neb",
  inhaled: "inhaled", inhaler: "inhaled", o2: "O2", oxygen: "O2", io: "IO",
};

const ROUTES: Route[] = ["IV", "IM", "PO", "SC", "SL", "PR", "neb", "inhaled", "topical", "IO", "O2"];

/** Map a route as the apps or the model send it ("NEB", "Topical", "o2",
 *  "oxygen", "oral") onto the formulary's Route; unknown words pass through. */
export function normaliseRoute(r: string | undefined): Route | undefined {
  if (!r) return undefined;
  const t = r.trim().toLowerCase();
  return ROUTES.find((x) => x.toLowerCase() === t) ?? ROUTE_WORDS[t] ?? (r as Route);
}

/** Deterministic parse of a free-text medication order — no LLM. */
export function parseMedicationDeterministic(text: string): MedicationOrder {
  const t = text.trim();
  const lower = t.toLowerCase();
  const spec = MEDICATION_DATABASE.find((m) =>
    m.aliases.some((a) => lower.includes(a)) || lower.includes(m.generic.toLowerCase()) || lower.includes(m.id));
  let route: Route | undefined;
  for (const [word, r] of Object.entries(ROUTE_WORDS)) if (new RegExp(`\\b${word}\\b`).test(lower)) { route = r; break; }
  const doseMatch = lower.match(/(\d+(?:\.\d+)?)\s*(mg|mcg|g|ml|l\/min|units?|puffs?)/);
  return {
    rawDrug: t,
    drugId: spec?.id,
    doseValue: doseMatch ? Number(doseMatch[1]) : undefined,
    doseUnit: doseMatch ? doseMatch[2] : undefined,
    route,
    freeText: t,
  };
}

/** Constrained prompt: the model may ONLY map text onto a known drug id + route +
 *  numeric dose. It can never introduce a drug outside the database or invent a
 *  consequence — the deterministic engine decides the effect. */
export function buildMedInterpreterRequest(text: string): ModelRequest {
  const ids = MEDICATION_DATABASE.map((m) => m.id);
  const system = [
    `You convert a clinician's free-text medication order into a structured order.`,
    `You may ONLY choose a drug from this list of ids (or "unknown"): ${JSON.stringify(ids)}.`,
    `Never invent a drug, a dose or an effect. If unsure, use "unknown".`,
    `Reply with ONLY JSON: {"drugId":string,"doseValue"?:number,"doseUnit"?:string,"route"?:"IV"|"IM"|"PO"|"SC"|"SL"|"PR"|"neb"|"inhaled"|"topical"|"IO"|"O2"}.`,
  ].join("\n");
  return { system, messages: [{ role: "user", content: text }], json: true, temperature: 0 };
}

export function parseMedInterpreterOutput(text: string, json: unknown): MedicationOrder {
  const o = (json ?? {}) as Record<string, unknown>;
  const drugId = typeof o.drugId === "string" && o.drugId !== "unknown" ? o.drugId : undefined;
  return {
    rawDrug: text,
    drugId: drugId && lookupMedication(drugId) ? lookupMedication(drugId)!.id : undefined,
    doseValue: typeof o.doseValue === "number" ? o.doseValue : undefined,
    doseUnit: typeof o.doseUnit === "string" ? o.doseUnit : undefined,
    route: typeof o.route === "string" ? (o.route as Route) : undefined,
    freeText: text,
  };
}

/** Deterministic-first interpretation. The optional `invoke` (Model Router role
 *  `nlu`) is called ONLY when the deterministic parser can't name the drug — so
 *  most orders cost zero LLM calls. */
export async function interpretMedication(
  text: string,
  invoke?: (req: ModelRequest) => Promise<{ text: string; json?: unknown }>,
): Promise<MedicationOrder> {
  const det = parseMedicationDeterministic(text);
  if (det.drugId || !invoke) return det;
  try {
    const res = await invoke(buildMedInterpreterRequest(text));
    const modelOrder = parseMedInterpreterOutput(text, res.json);
    // Keep any dose/route the deterministic parser already found.
    return { ...modelOrder, doseValue: modelOrder.doseValue ?? det.doseValue, doseUnit: modelOrder.doseUnit ?? det.doseUnit, route: modelOrder.route ?? det.route };
  } catch {
    return det;
  }
}

/** In-date treatment effects for the physiology engine, derived from the
 *  medications currently within their duration window. Deterministic. */
export function activeTreatmentEffects(state: PatientState, truth: CaseTruth, nowMin: number): PhysiologyEffect[] {
  const effects: PhysiologyEffect[] = [];
  for (const m of state.medications) {
    const spec = lookupMedication(m.drugClass ? m.name : m.name);
    if (!spec) continue;
    const started = m.startedAtMin ?? 0;
    if (nowMin - started > spec.durationMin) continue; // effect worn off
    const eff = truth.pharmacology.effects?.[spec.id] ?? spec.expectedEffect;
    if (eff.kind !== "harmful" && (eff.vitalsDelta || eff.trajectory)) {
      effects.push({ trajectory: eff.trajectory, vitalsDelta: eff.vitalsDelta, resolvesComplication: eff.resolvesComplication });
    }
  }
  return effects;
}

function norm(s: string): string { return s.trim().toLowerCase(); }
export type { VitalSigns };
