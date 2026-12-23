// =============================================================================
// Curion — AMC debrief: time management + fluency measurements (pure, tested).
//
// Everything here is MEASURED or COUNTED, never estimated by a model:
//   • the app records each part on its exam clock (millisecond precision, the
//     AI's reply lag already left out): when the candidate started and stopped
//     speaking or typing, when each reply played, how each part ended;
//   • this file turns that into time per part, pauses (thinking vs unproductive),
//     unused time, speaking rate, and text indicators (filler words, repeats,
//     long questions) counted from the server's own transcript.
// When the app didn't record timing (older builds, a resumed station), the
// result says so (`measured: false`) instead of guessing.
// Tests: timing_test.ts
// =============================================================================

import type { AttemptLine, StationTask } from "./types.ts";

// ---- Thresholds (seconds) — tune here ------------------------------------------------
/** A gap up to this long between turns is just natural conversation. */
export const NATURAL_GAP = 4;
/** Up to this long it's a thinking pause; longer is unproductive. */
export const THINKING_MAX = 10;
/** At the start of a part, planning up to this long is normal. */
export const OPENING_PLAN = 15;
/** Silence at the end of a part that ran out of time counts once it's this long. */
export const END_IDLE = 20;

// ---- Telemetry from the app -----------------------------------------------------------

export interface TelemetryEvent {
  /** "c" = something the candidate said or typed; "r" = a reply played. */
  k: "c" | "r";
  /** Start on the part's clock (s). Null when it wasn't detected. */
  s: number | null;
  /** End on the part's clock (s). */
  e: number;
  typed?: boolean;
  /** Reply only: false when it came as text with no voice. */
  audio?: boolean;
}
export interface TelemetryPart {
  i: number;
  allotted: number;
  /** Clock time used when the part ended. */
  used: number | null;
  /** How it ended: the time ran out, Next, or the station finished. */
  ended: "time" | "next" | "finish" | null;
  ev: TelemetryEvent[];
}
export interface Telemetry { v: 1; parts: TelemetryPart[] }

const num = (v: unknown): number | null => {
  const n = Number(v);
  return v === null || v === undefined || v === "" || !Number.isFinite(n) ? null : n;
};
const ms = (n: number) => Math.round(n * 1000) / 1000;

/** Validate and clamp what the app sent (it can't affect the marks, only the debrief). */
export function sanitiseTelemetry(raw: unknown, tasks: Pick<StationTask, "seconds">[]): Telemetry | null {
  if (!raw || typeof raw !== "object") return null;
  const parts = (raw as { parts?: unknown }).parts;
  if (!Array.isArray(parts)) return null;
  const out: TelemetryPart[] = [];
  for (const p of parts.slice(0, 12) as Record<string, unknown>[]) {
    const i = num(p?.i);
    if (i === null || !Number.isInteger(i) || i < 0 || i >= tasks.length) continue;
    if (out.some((o) => o.i === i)) continue;
    const allotted = tasks[i].seconds;
    const cap = (n: number) => ms(Math.min(allotted, Math.max(0, n)));
    const used = num(p.used);
    const ended = p.ended === "time" || p.ended === "next" || p.ended === "finish" ? p.ended : null;
    const ev: TelemetryEvent[] = [];
    for (const e of (Array.isArray(p.ev) ? p.ev : []).slice(0, 400) as Record<string, unknown>[]) {
      const k = e?.k === "c" || e?.k === "r" ? e.k : null;
      const end = num(e?.e);
      if (!k || end === null) continue;
      let s = num(e.s);
      if (s !== null && s > end) s = null;
      ev.push({ k, s: s === null ? null : cap(s), e: cap(end),
                ...(e.typed === true ? { typed: true } : {}), ...(k === "r" ? { audio: e.audio !== false } : {}) });
    }
    ev.sort((a, b) => (a.s ?? a.e) - (b.s ?? b.e));
    out.push({ i, allotted, used: used === null ? null : cap(used), ended, ev });
  }
  return out.length ? { v: 1, parts: out.sort((a, b) => a.i - b.i) } : null;
}

// ---- Analysis -----------------------------------------------------------------------

export type PauseKind = "opening" | "after_reply" | "between_statements" | "end";
export interface Pause {
  task_index: number;
  /** When the silence began, on the part's clock (s). */
  at: number;
  seconds: number;
  kind: PauseKind;
  class: "thinking" | "unproductive";
  /** The start of what the candidate said next (server transcript), if linked. */
  before: string;
}
export interface PartTiming {
  index: number; label: string; type: string;
  allotted: number;
  /** Null when the part wasn't recorded. */
  used: number | null;
  unused: number | null;
  ended: string | null;
  speaking: number;   // candidate voice
  typing: number;     // candidate composing typed lines
  replies: number;    // patient / examiner voice
  thinking: number;   // thinking pauses
  unproductive: number; // unproductive pauses incl. silence until time ran out
  measured: boolean;
}
export interface SpeechMetrics {
  voice_lines: number;
  typed_lines: number;
  words: number;
  /** Seconds the candidate was speaking (voice lines with a detected start). */
  speaking_seconds: number;
  /** Words per minute while speaking; null when not measurable. */
  wpm: number | null;
  fillers: { count: number; per_100_words: number; top: [string, number][] };
  /** Immediate repeats such as "do you do you". */
  repeats: number;
  /** Questions / statements over 30 words. */
  long_utterances: number;
  avg_words: number;
}
export interface TimingAnalysis {
  v: 1;
  measured: boolean;
  /** What couldn't be measured, in plain words. */
  limits: string[];
  total_allotted: number;
  total_used: number | null;
  parts: PartTiming[];
  pauses: Pause[];
  speech: SpeechMetrics;
}

const round1 = (n: number) => Math.round(n * 10) / 10;

export function analyseTiming(telemetry: Telemetry | null, tasks: StationTask[], lines: AttemptLine[]): TimingAnalysis {
  const limits: string[] = [];
  const pauses: Pause[] = [];
  const parts: PartTiming[] = [];
  const linkedVoice: { words: number; seconds: number }[] = [];
  let undetectedStarts = 0;

  tasks.forEach((t, i) => {
    const part = telemetry?.parts.find((p) => p.i === i) ?? null;
    const cand = lines.filter((l) => l.task_index === i && l.speaker === "candidate");
    const base: PartTiming = { index: i, label: t.label, type: t.type, allotted: t.seconds, used: null, unused: null,
      ended: null, speaking: 0, typing: 0, replies: 0, thinking: 0, unproductive: 0, measured: false };
    if (!part || part.used === null) { parts.push(base); return; }

    // Link the app's candidate events to the server's lines (same order, same typed flag).
    const cEv = part.ev.filter((e) => e.k === "c");
    const linked = cEv.length === cand.length && cEv.every((e, j) => !!e.typed === !!cand[j].typed);
    const p: PartTiming = { ...base, used: part.used, unused: round1(Math.max(0, t.seconds - part.used)),
      ended: part.ended, measured: true };

    let cursor = 0;            // end of the last thing heard
    let lastKind: "start" | "c" | "r" = "start";
    let cIdx = 0;
    for (const e of part.ev) {
      if (e.k === "r") {
        const s = e.s ?? e.e;
        p.replies += Math.max(0, e.e - s);
        cursor = Math.max(cursor, e.e);
        lastKind = "r";
        continue;
      }
      const line = linked ? cand[cIdx] : undefined;
      cIdx++;
      if (e.s === null) {
        undetectedStarts++;
      } else {
        const dur = Math.max(0, e.e - e.s);
        if (e.typed) p.typing += dur; else {
          p.speaking += dur;
          if (line) linkedVoice.push({ words: wordCount(line.text), seconds: dur });
        }
        const gap = e.s - cursor;
        const kind: PauseKind = lastKind === "start" ? "opening" : lastKind === "r" ? "after_reply" : "between_statements";
        const limit = kind === "opening" ? OPENING_PLAN : THINKING_MAX;
        if (gap > NATURAL_GAP || (kind === "opening" && gap > OPENING_PLAN)) {
          const cls = gap > limit ? "unproductive" : "thinking";
          if (kind === "opening" && cls === "thinking") {
            p.thinking += gap;            // planning at the start is expected
          } else {
            if (cls === "thinking") p.thinking += gap; else p.unproductive += gap;
            pauses.push({ task_index: i, at: ms(cursor), seconds: round1(gap), kind, class: cls,
                          before: line ? snippet(line.text) : "" });
          }
        }
      }
      cursor = Math.max(cursor, e.e);
      lastKind = "c";
    }
    // Silence at the end of a part that ran until the bell.
    if (part.ended === "time") {
      const idle = part.used - cursor;
      if (idle >= END_IDLE) {
        p.unproductive += idle;
        pauses.push({ task_index: i, at: ms(cursor), seconds: round1(idle), kind: "end", class: "unproductive", before: "" });
      }
    }
    for (const k of ["speaking", "typing", "replies", "thinking", "unproductive"] as const) p[k] = round1(p[k]);
    parts.push(p);
  });

  const measuredParts = parts.filter((p) => p.measured);
  const measured = measuredParts.length > 0;
  if (!measured) limits.push("Detailed timing wasn't recorded for this attempt, so pauses and time per part can't be shown.");
  else if (measuredParts.length < parts.length) limits.push("Timing was recorded for only some parts (the station was resumed or interrupted).");
  if (undetectedStarts > 0) limits.push(`The start of ${undetectedStarts} spoken line${undetectedStarts === 1 ? "" : "s"} wasn't detected, so the pause before ${undetectedStarts === 1 ? "it" : "them"} isn't counted.`);

  const speech = speechMetrics(lines, linkedVoice);
  if (measured && speech.voice_lines > 0 && speech.wpm === null) limits.push("Too little was spoken (with a detected start) to measure a speaking rate.");

  return {
    v: 1, measured, limits,
    total_allotted: tasks.reduce((s, t) => s + t.seconds, 0),
    total_used: measured ? round1(measuredParts.reduce((s, p) => s + (p.used ?? 0), 0)) : null,
    parts, pauses, speech,
  };
}

// ---- Text indicators (server transcript) -------------------------------------------

export function wordCount(s: string): number {
  return (s.match(/[A-Za-z0-9']+/g) ?? []).length;
}

function snippet(s: string): string {
  const t = s.trim().replace(/\s+/g, " ");
  return t.length > 70 ? t.slice(0, 67).replace(/\s+\S*$/, "") + "…" : t;
}

const FILLERS: [string, RegExp][] = [
  ["um", /\b(?:um+|umm+|erm+)\b/gi],
  ["uh", /\b(?:uh+|er|ah+)\b/gi],
  ["hmm", /\bhm+\b/gi],
  // "you know" as a filler — not "do you know", "did you know", "you know what/if/when".
  ["you know", /(?<!\b(?:do|did|does|would|don't|didn't)\s)\byou know\b(?!\s+(?:what|if|when|where|why|how|whether|about|anyone|of)\b)/gi],
  // "like" only where it's clearly a filler: set off by commas or followed by a filler.
  ["like", /(?:^|,\s*)like\s*,|\blike\s+(?:um|uh|you know)\b/gi],
  ["I mean", /(?:^|,\s*)I mean\b/gi],
];

/** Counts from what the candidate said (voice lines; typed text is excluded from
 *  speech indicators). Speech-to-text can drop fillers, so counts are a minimum. */
export function speechMetrics(lines: AttemptLine[], linkedVoice: { words: number; seconds: number }[]): SpeechMetrics {
  const cand = lines.filter((l) => l.speaker === "candidate");
  const voice = cand.filter((l) => !l.typed);
  const words = cand.reduce((s, l) => s + wordCount(l.text), 0);
  const voiceWords = voice.reduce((s, l) => s + wordCount(l.text), 0);
  const counts = new Map<string, number>();
  let repeats = 0;
  for (const l of voice) {
    for (const [name, re] of FILLERS) {
      const n = (l.text.match(re) ?? []).length;
      if (n) counts.set(name, (counts.get(name) ?? 0) + n);
    }
    repeats += countRepeats(l.text);
  }
  const fillerCount = [...counts.values()].reduce((a, b) => a + b, 0);
  const secs = linkedVoice.reduce((s, x) => s + x.seconds, 0);
  const wds = linkedVoice.reduce((s, x) => s + x.words, 0);
  return {
    voice_lines: voice.length,
    typed_lines: cand.length - voice.length,
    words,
    speaking_seconds: round1(secs),
    wpm: secs >= 20 && wds >= 30 ? Math.round(wds / (secs / 60)) : null,
    fillers: {
      count: fillerCount,
      per_100_words: voiceWords ? round1((fillerCount / voiceWords) * 100) : 0,
      top: [...counts.entries()].sort((a, b) => b[1] - a[1]).slice(0, 3),
    },
    repeats,
    long_utterances: cand.filter((l) => wordCount(l.text) > 30).length,
    avg_words: cand.length ? round1(words / cand.length) : 0,
  };
}

/** Immediate repeats of one to three words ("the the", "do you do you"). */
export function countRepeats(text: string): number {
  const w = (text.toLowerCase().match(/[a-z']+/g) ?? []);
  let n = 0;
  for (let i = 0; i < w.length; ) {
    let hit = 0;
    for (const len of [3, 2, 1]) {
      if (i + 2 * len > w.length) continue;
      const a = w.slice(i, i + len).join(" "), b = w.slice(i + len, i + 2 * len).join(" ");
      // Single-word repeats that are normal English ("very very", "no no", "bye bye") don't count.
      if (a === b && !(len === 1 && /^(very|no|yes|bye|so|really|ok|okay)$/.test(a))) { hit = len; break; }
    }
    if (hit) { n++; i += hit * 2; } else i++;
  }
  return n;
}
