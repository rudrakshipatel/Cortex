// =============================================================================
// Cortex — Physiology Engine
//
// DETERMINISTIC modelling of how the patient's body behaves over time: vital
// signs, disease severity, progression, treatment response, deterioration,
// recovery, complications and time-dependent change. No LLM is ever involved —
// every number comes from the case's configurable physiology rules + the current
// Patient State. Example encoded by config: untreated sepsis → rising HR →
// falling BP → worsening state → complication.
// =============================================================================

import type { VitalSigns, Severity } from "./patient_state.ts";

/** A deterministic effect a treatment exerts on physiology (shared with the
 *  Pharmacology Engine, which maps a drug's action onto this shape). */
export interface PhysiologyEffect {
  trajectory?: "improving" | "stable" | "worsening";
  /** Signed nudges applied to the current vitals, pulling toward the effect. */
  vitalsDelta?: Partial<VitalSigns>;
  /** Complication id this effect treats (removes it from the active set). */
  resolvesComplication?: string;
}

/** A time/severity-triggered complication (e.g. "AKI", "cardiac arrest"). */
export interface Complication {
  id: string;
  name: string;
  triggerAfterMin?: number;             // fires once the encounter passes this sim-minute…
  triggerIfSeverityAtLeast?: Severity;  // …and/or once severity reaches this level
  vitalsEffect?: Partial<VitalSigns>;   // deterministic shift applied when it fires
  raisesSeverityTo?: Severity;
  note?: string;
}

/** Per-case physiology configuration (superset of the old baseline/deteriorated). */
export interface PhysiologyConfig {
  baseline: VitalSigns;
  deteriorated: VitalSigns;             // where vitals head when worsening + untreated
  recovered?: VitalSigns;               // where vitals head when improving (default = baseline)
  minutesToCritical?: number;           // baseline → deteriorated at full worsening
  complications?: Complication[];
}

export interface PhysiologyStepInput {
  vitals: VitalSigns;
  timeElapsedMin: number;
  severity: Severity;
  trajectory: "improving" | "stable" | "worsening";
  minutes: number;                      // minutes to advance
  activeEffects?: PhysiologyEffect[];   // in-date treatment effects
  triggeredComplicationIds?: string[];  // complications already active (won't re-fire)
}

export interface PhysiologyStepResult {
  vitals: VitalSigns;
  severity: Severity;
  trajectory: "improving" | "stable" | "worsening";
  complicationsTriggered: Complication[];
}

const SEVERITY_ORDER: Severity[] = ["none", "mild", "moderate", "severe", "critical"];
function sevAtLeast(a: Severity, b: Severity): boolean {
  return SEVERITY_ORDER.indexOf(a) >= SEVERITY_ORDER.indexOf(b);
}
function maxSeverity(a: Severity, b: Severity): Severity {
  return SEVERITY_ORDER.indexOf(a) >= SEVERITY_ORDER.indexOf(b) ? a : b;
}

export class PhysiologyEngine {
  constructor(private readonly config: PhysiologyConfig) {}

  /** Advance physiology by `minutes`, deterministically. */
  step(input: PhysiologyStepInput): PhysiologyStepResult {
    const window = this.config.minutesToCritical ?? 60;
    const frac = clamp(input.minutes / window, 0, 1);

    const target: VitalSigns =
      input.trajectory === "worsening" ? this.config.deteriorated
      : input.trajectory === "improving" ? (this.config.recovered ?? this.config.baseline)
      : input.vitals; // stable → hold

    // 1) Drift current → target over the elapsed slice.
    let vitals: VitalSigns = {
      hr: lerp(input.vitals.hr, target.hr, frac),
      sbp: lerp(input.vitals.sbp, target.sbp, frac),
      dbp: lerp(input.vitals.dbp, target.dbp, frac),
      rr: lerp(input.vitals.rr, target.rr, frac),
      spo2: lerp(input.vitals.spo2, target.spo2, frac),
      tempC: lerp(input.vitals.tempC, target.tempC, frac, 1),
      gcs: lerp(input.vitals.gcs, target.gcs, frac),
      bmi: input.vitals.bmi,
      painScore: lerp(input.vitals.painScore, target.painScore, frac),
      capturedAtMin: input.timeElapsedMin + input.minutes,
    };

    // 2) Apply in-date treatment effects (scaled by the slice).
    for (const eff of input.activeEffects ?? []) {
      if (eff.vitalsDelta) vitals = applyDelta(vitals, eff.vitalsDelta, frac);
    }

    // 3) Fire any newly-eligible complications (deterministic triggers).
    let severity = input.severity;
    const already = new Set(input.triggeredComplicationIds ?? []);
    const triggered: Complication[] = [];
    const elapsed = input.timeElapsedMin + input.minutes;
    for (const c of this.config.complications ?? []) {
      if (already.has(c.id)) continue;
      const byTime = c.triggerAfterMin !== undefined && elapsed >= c.triggerAfterMin;
      const bySev = c.triggerIfSeverityAtLeast !== undefined && sevAtLeast(severity, c.triggerIfSeverityAtLeast);
      // Complications only progress while the disease is worsening.
      if (input.trajectory === "worsening" && (byTime || bySev)) {
        triggered.push(c);
        if (c.vitalsEffect) vitals = applyDelta(vitals, c.vitalsEffect, 1);
        if (c.raisesSeverityTo) severity = maxSeverity(severity, c.raisesSeverityTo);
      }
    }

    return { vitals: clampVitals(vitals), severity, trajectory: input.trajectory, complicationsTriggered: triggered };
  }
}

// ---- helpers ---------------------------------------------------------------

function clamp(x: number, lo: number, hi: number): number { return Math.max(lo, Math.min(hi, x)); }

/** Keep every vital within survivable physiologic bounds, so drift + treatment
 *  effects + complications can never produce impossible values (e.g. a treated
 *  hypertensive settling at 120/80 instead of crashing to 50/20). Genuinely
 *  critical values are still reachable, just not absurd ones. */
function clampVitals(v: VitalSigns): VitalSigns {
  const c = (x: number | undefined, lo: number, hi: number) => x === undefined ? undefined : clamp(x, lo, hi);
  const out: VitalSigns = {
    ...v,
    hr: c(v.hr, 25, 220),
    sbp: c(v.sbp, 50, 260),
    dbp: c(v.dbp, 25, 160),
    rr: c(v.rr, 4, 60),
    spo2: c(v.spo2, 50, 100),
    tempC: v.tempC === undefined ? undefined : round(clamp(v.tempC, 33, 43), 1),
    gcs: c(v.gcs, 3, 15),
    painScore: c(v.painScore, 0, 10),
  };
  // Diastolic must stay below systolic.
  if (out.sbp !== undefined && out.dbp !== undefined && out.dbp >= out.sbp) out.dbp = Math.max(25, out.sbp - 10);
  return out;
}

function round(v: number, decimals: number): number {
  const p = Math.pow(10, decimals);
  return Math.round(v * p) / p;
}

function lerp(from?: number, to?: number, t = 0, decimals = 0): number | undefined {
  if (from === undefined) return to;
  if (to === undefined) return from;
  return round(from + (to - from) * t, decimals);
}

function applyDelta(v: VitalSigns, delta: Partial<VitalSigns>, scale: number): VitalSigns {
  const out: VitalSigns = { ...v };
  for (const k of Object.keys(delta) as (keyof VitalSigns)[]) {
    const d = delta[k];
    if (typeof d !== "number") continue;
    const base = out[k];
    out[k] = round((typeof base === "number" ? base : 0) + d * scale, k === "tempC" ? 1 : 0);
  }
  return out;
}
