// =============================================================================
// Curion — AMC marking: the deterministic parts (pure, unit-tested).
//
// The model marks each station (twice, at low temperature). This file:
//   • normalises a pass (clamps scores, keeps only the station's domains),
//   • enforces the HARD rules the scheme says are never overridden
//     (unsafe → fail; ≥ 2 key steps missed → global ≤ 3; a core domain at 1–2 →
//     global ≤ 2; the core task not attempted → fail; approach never raises it),
//   • combines passes: if the two global ratings differ by more than 1, a third
//     pass is requested and the MIDDLE one is used; otherwise the stricter
//     (lower) of the two is used. Every threshold is tunable here.
// =============================================================================

import { CORE_DOMAINS, DOMAINS, type AttemptLine, type MainFocus } from "./types.ts";

export const PASS_MARK = 4;
/** Two passes further apart than this trigger a third. */
export const DISAGREEMENT = 1;

export interface DomainMark { key: string; name: string; score: number; reason: string; evidence: string[] }
export interface KeyStepMark { text: string; domain: string; observed: boolean; evidence: string }
export interface MarkPass {
  key_steps: KeyStepMark[];
  domains: DomainMark[];
  mistakes: { quote: string; issue: string; better: string }[];
  unsafe: { flag: boolean; reason: string };
  global_rating: number;
  global_reason: string;
  ideal_answer: string[];
  summary: string;
  /** Hard rules that changed the model's global rating (shown for transparency). */
  adjustments?: string[];
}

const clampInt = (n: unknown, lo: number, hi: number) => {
  const v = Math.round(Number(n));
  return Number.isFinite(v) ? Math.min(hi, Math.max(lo, v)) : lo;
};
const str = (v: unknown) => (typeof v === "string" ? v : v == null ? "" : String(v));

/** Coerce a model pass into the result shape, keeping the station's domains in order. */
export function normalisePass(raw: Record<string, unknown>, stationDomains: { key: string; name?: string }[]): MarkPass {
  const byKey = new Map<string, Record<string, unknown>>();
  for (const d of (Array.isArray(raw.domains) ? raw.domains : []) as Record<string, unknown>[]) {
    if (d && typeof d.key === "string") byKey.set(d.key, d);
  }
  const wanted: { key: string; name?: string }[] = stationDomains.length ? stationDomains : [...byKey.keys()].map((key) => ({ key }));
  const domains: DomainMark[] = wanted.map((sd) => {
    const d = byKey.get(sd.key) ?? {};
    return {
      key: sd.key,
      name: str(sd.name) || str(d.name) || DOMAINS[sd.key] || sd.key,
      score: clampInt(d.score, 0, 7),
      reason: str(d.reason),
      evidence: Array.isArray(d.evidence) ? (d.evidence as unknown[]).map(str).filter(Boolean).slice(0, 4) : [],
    };
  });
  const unsafeRaw = (raw.unsafe ?? {}) as Record<string, unknown>;
  return {
    key_steps: ((Array.isArray(raw.key_steps) ? raw.key_steps : []) as Record<string, unknown>[]).map((k) => ({
      text: str(k.text), domain: str(k.domain), observed: k.observed === true, evidence: str(k.evidence),
    })).filter((k) => k.text),
    domains,
    mistakes: ((Array.isArray(raw.mistakes) ? raw.mistakes : []) as Record<string, unknown>[]).map((m) => ({
      quote: str(m.quote), issue: str(m.issue), better: str(m.better),
    })).filter((m) => m.issue).slice(0, 6),
    unsafe: { flag: unsafeRaw.flag === true, reason: str(unsafeRaw.reason) },
    global_rating: clampInt(raw.global_rating, 1, 7),
    global_reason: str(raw.global_reason),
    ideal_answer: (Array.isArray(raw.ideal_answer) ? raw.ideal_answer : []).map(str).filter(Boolean).slice(0, 10),
    summary: str(raw.summary),
  };
}

/** Apply the scheme's non-negotiable caps to one pass. */
export function applyHardRules(p: MarkPass, focus: MainFocus): MarkPass {
  const out: MarkPass = { ...p, domains: p.domains.map((d) => ({ ...d })), adjustments: [...(p.adjustments ?? [])] };
  let g = out.global_rating;
  const cap = (max: number, why: string) => { if (g > max) { g = max; out.adjustments!.push(why); } };

  if (out.unsafe.flag) {
    for (const d of out.domains) if (d.score > 2 && d.reason && /unsafe/i.test(d.reason)) d.score = 2;
    cap(PASS_MARK - 1, "Unsafe practice — the station is a fail.");
  }
  const missed = out.key_steps.filter((k) => !k.observed).length;
  if (missed >= 2) cap(PASS_MARK - 1, `${missed} key steps were missed.`);

  const core = (CORE_DOMAINS[focus] ?? []).map((k) => out.domains.find((d) => d.key === k)).filter(Boolean) as DomainMark[];
  if (core.some((d) => d.score === 0)) cap(PASS_MARK - 1, "The core task was not attempted.");
  if (core.some((d) => d.score >= 1 && d.score <= 2)) cap(2, "A core domain was scored 1–2.");

  // Approach to patient can never raise the global above the best core domain + 1.
  const coreScores = core.map((d) => d.score).filter((s) => s > 0);
  if (coreScores.length) cap(Math.min(7, Math.max(...coreScores) + 1), "The global can't exceed the core domains by more than 1.");

  out.global_rating = clampInt(g, 1, 7);
  return out;
}

/** True when a third pass is needed. */
export function needsThirdPass(a: MarkPass, b: MarkPass): boolean {
  return Math.abs(a.global_rating - b.global_rating) > DISAGREEMENT;
}

/** Choose the final pass: the middle of three, else the stricter of two. */
export function choosePass(passes: MarkPass[]): MarkPass {
  if (!passes.length) throw new Error("no passes");
  const sorted = [...passes].sort((x, y) => x.global_rating - y.global_rating);
  if (sorted.length >= 3) return sorted[Math.floor(sorted.length / 2)];
  return sorted[0];
}

/** Seconds of each task during which the candidate was speaking: the span from
 *  their first to last line, plus a few seconds for the last utterance. */
export function timeUsedPerTask(lines: AttemptLine[], taskCount: number): Record<number, number> {
  const out: Record<number, number> = {};
  for (let i = 0; i < taskCount; i++) {
    const ts = lines.filter((l) => l.task_index === i && l.speaker === "candidate")
      .map((l) => Number(l.at_second)).filter((n) => Number.isFinite(n));
    out[i] = ts.length ? Math.round(Math.max(...ts) - Math.min(...ts) + 5) : 0;
  }
  return out;
}

export const passed = (p: MarkPass) => p.global_rating >= PASS_MARK;
