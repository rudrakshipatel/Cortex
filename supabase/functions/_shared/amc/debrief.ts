// =============================================================================
// Curion — AMC debrief: "Where you lost points", time-management feedback,
// communication fluency and the Australian clinical practice perspective.
//
// Written by ONE extra model call AFTER the marks are final. The final marks
// (domains, key steps, the examiner's notes, unsafe) are given to it as ground
// truth, so the debrief explains the marks and never re-marks the station.
// normaliseDebrief() then enforces the rules in code:
//   • only the station's own domains; nothing "missed" that the marks say was done;
//   • quotes must be words the candidate actually said (server transcript);
//   • guideline references only to the station's own Australian guidelines;
//   • "OSCE" is always written as "AMC".
// Tests: debrief_test.ts
// =============================================================================

import { DOMAINS, type AttemptLine, type Station } from "./types.ts";
import type { MarkPass } from "./marking.ts";
import type { TimingAnalysis } from "./timing.ts";

export type Severity = "critical" | "major" | "minor";
export type LostKind = "not_done" | "inadequate" | "poorly_communicated";
export type PracticeArea = "patient_safety" | "communication_cultural_safety" | "evidence_based_management"
  | "follow_up" | "professionalism";
export type Performance = "demonstrated" | "partial" | "not_demonstrated";

export interface LostPoint {
  domain: string; title: string; severity: Severity; kind: LostKind;
  missed: string; why: string; next_time: string; evidence: string;
}
export interface Fluency {
  rating: number; strengths: string[]; improve: string[]; recommendation: string;
  examples: { quote: string; note: string }[];
}
export interface PracticePoint {
  area: PracticeArea; consideration: string; expected: string; performance: Performance;
  why: string; improve: string; source: string;
}
export interface Debrief {
  lost_points: LostPoint[];
  time_feedback: string;
  fluency: Fluency | null;
  australian_practice: PracticePoint[];
}

const SEVERITIES: Severity[] = ["critical", "major", "minor"];
const KINDS: LostKind[] = ["not_done", "inadequate", "poorly_communicated"];
const AREAS: PracticeArea[] = ["patient_safety", "communication_cultural_safety", "evidence_based_management", "follow_up", "professionalism"];
const PERFS: Performance[] = ["demonstrated", "partial", "not_demonstrated"];

// ---- Prompt ----------------------------------------------------------------------------

export const DEBRIEF_SYSTEM = `You are a senior Australian Medical Council (AMC) Clinical Examination examiner writing the detailed debrief for ONE completed AMC station. The station has ALREADY been marked. Your job is to EXPLAIN the final marks to the candidate so they improve — not to re-mark it. Always call it an "AMC station" or "the AMC exam"; never use the word "OSCE".

The standard is a newly graduated Australian medical student about to start internship. Use Australian English and Australian clinical practice.

GROUND TRUTH — never contradict it:
- FINAL MARKS: the domain scores and reasons, the key steps (observed true/false), the examiner's notes and the unsafe flag. A key step marked observed is NEVER listed as missed. Something a domain reason says was done well is never listed as missed. A domain scored 6–7 has at most minor points.
- TRANSCRIPT: only what the candidate actually said, in the task where they said it. Quote exactly; never invent or paraphrase inside quotes.
- TIME ANALYSIS: measured by the app. Use its numbers as given; never invent durations, pauses or rates. If "measured" is false, say detailed timing wasn't recorded.

Return ONLY this JSON object:
{
  "lost_points": [ {
    "domain": string,       // one of the station's marked domain keys
    "title": string,        // short, e.g. "Medication history", "Diagnostic specificity"
    "severity": "critical" | "major" | "minor",
    "kind": "not_done" | "inadequate" | "poorly_communicated",
    "missed": string,       // what exactly the candidate missed or did inadequately, specific to this patient
    "why": string,          // why the examiner expects it in THIS scenario
    "next_time": string,    // what to do or say next time — concrete, with example wording where useful
    "evidence": string      // the candidate's exact words when they attempted it inadequately or worded it poorly; "" when never done
  } ],
  "time_feedback": string,  // 1–3 sentences interpreting the TIME ANALYSIS for this station
  "fluency": {
    "rating": 1-7 integer,
    "strengths": [string],  // 1–2, specific
    "improve": [string],    // 1–2, specific
    "recommendation": string,
    "examples": [ { "quote": string, "note": string } ]   // 0–3 exact quotes of the candidate with a short note
  },
  "australian_practice": [ {
    "area": "patient_safety" | "communication_cultural_safety" | "evidence_based_management" | "follow_up" | "professionalism",
    "consideration": string,   // e.g. "Screening for secondary headache red flags", "Safety-netting"
    "expected": string,        // what Australian practice expects here, for this patient
    "performance": "demonstrated" | "partial" | "not_demonstrated",
    "why": string,             // the clinical / professional / patient-safety significance
    "improve": string,         // practical advice ("Keep doing this" when demonstrated)
    "source": string           // EXACTLY one title from the station's GUIDELINES list, or ""
  } ]
}

LOST POINTS
- Organise by the station's marked domains only (keys given). Each meaningful point lost goes in the ONE most relevant domain — never list the same underlying omission twice in different domains unless it had a genuinely separate consequence.
- Base every item on the mark sheet (checklist items, key steps, examiner expectations) and the transcript. Nothing generic that could apply to any station. Skip anything not applicable to this station or task.
- "not_done" = never asked/done; "inadequate" = attempted but incomplete or wrong; "poorly_communicated" = right content but poorly worded (jargon, closed/leading/double-barrelled question, no plain-language explanation, not checking understanding).
- Severity from the clinical context and the mark sheet, NOT just from being omitted:
  critical = a potentially dangerous omission or action (e.g. a missed red flag, unsafe advice, a missed contraindication). Rare. A critical item is about clinical significance; it does not by itself mean the station was failed.
  major = an essential / important item that materially affects the history, examination, diagnosis, investigations or management (e.g. a missed key step or essential checklist item).
  minor = a less consequential omission or a technique / completeness improvement.
- If a domain was fully covered, return no items for it. Never invent mistakes. Usually 0–4 items per domain.

TIME FEEDBACK
- Interpret how the time was used part by part: where most time went, unproductive pauses (with their measured length and where they happened), unused time, and whether a later part was squeezed. Practical, specific, kind. If not measured, say detailed timing wasn't recorded and comment only on what the transcript shows (e.g. a part with very little said).

FLUENCY (a Curion feedback metric, NOT an official AMC domain)
- Rate effective professional communication 1–7 (7 excellent · 4 adequate · 1 very poor): speech continuity, natural and concise questions, clarity and logical sequence, plain language with the patient, empathy, active listening (responding to what the patient said), and presenting reasoning clearly while acknowledging uncertainty appropriately.
- Use the TIME ANALYSIS speech indicators (pauses, filler words, repeats, long utterances, speaking rate). Speech-to-text can drop filler words, so filler counts are a minimum.
- Never mark down an accent, a first language other than English, or minor grammar that does not affect clarity. Never claim the candidate felt nervous or lacked confidence from pauses alone — describe only what is observable (e.g. a long pause before giving the diagnosis, hedging phrases).
- If most lines were TYPED, judge only clarity, structure and wording, and say speech fluency couldn't be assessed for typed answers.
- If the candidate said almost nothing, return "fluency": null.

AUSTRALIAN CLINICAL PRACTICE PERSPECTIVE
- 0–5 considerations, ONLY those relevant to this scenario and its tasks (e.g. red-flag screening and escalation, contraindications and medication safety, plain-language and culturally safe communication, interpreter needs, shared decision-making, consent and confidentiality, safety-netting, follow-up and referral pathways, continuity of care).
- Do not assume the patient's cultural identity or needs; raise cultural safety, interpreters or Aboriginal and Torres Strait Islander considerations ONLY when the scenario makes them relevant.
- Mark "demonstrated" when the candidate did it well — acknowledge it rather than manufacturing a deficiency.
- "source": only a title copied exactly from the GUIDELINES list below, and only when that guideline genuinely supports the point; otherwise "". Never cite any other guideline, organisation, document, year or edition, and never present a recommendation as an official Australian guideline unless it is in that list.

STYLE: concise, specific, clinically accurate, actionable; each field 1–2 sentences; plain Australian English. Output ONLY the JSON object.`;

const j = (v: unknown) => JSON.stringify(v ?? null, null, 2);
const fmt = (s: number | null) => {
  if (s === null) return "not recorded";
  const n = Math.max(0, Math.round(s));
  return `${Math.floor(n / 60)}:${String(n % 60).padStart(2, "0")}`;
};

export function debriefUser(station: Station, lines: AttemptLine[], final: MarkPass, timing: TimingAnalysis,
                            guidelines: string[]): string {
  const transcript = station.tasks.map((t, i) => {
    const ls = lines.filter((l) => l.task_index === i);
    const body = ls.length
      ? ls.map((l) => `  ${l.speaker.toUpperCase()}${l.typed ? " (typed)" : ""}: ${l.text}`).join("\n")
      : "  (nothing said in this task)";
    return `TASK ${i + 1} — ${t.label} (${Math.round(t.seconds / 60)} min): ${t.instruction}\n${body}`;
  }).join("\n\n");
  const time = {
    measured: timing.measured,
    limits: timing.limits,
    total: `${fmt(timing.total_used)} used of ${fmt(timing.total_allotted)}`,
    parts: timing.parts.map((p) => ({
      part: p.label, allotted: fmt(p.allotted), used: fmt(p.used), unused: fmt(p.unused), ended: p.ended,
      candidate_speaking: p.measured ? fmt(p.speaking) : "not recorded",
      typing: p.measured ? fmt(p.typing) : "not recorded",
      replies: p.measured ? fmt(p.replies) : "not recorded",
      thinking_pauses: p.measured ? fmt(p.thinking) : "not recorded",
      unproductive_pauses: p.measured ? fmt(p.unproductive) : "not recorded",
    })),
    pauses: timing.pauses.map((p) => ({
      part: station.tasks[p.task_index]?.label, at: fmt(p.at), seconds: p.seconds, kind: p.kind, class: p.class,
      next_said: p.before,
    })),
    speech: timing.speech,
  };
  return `STATION: ${station.title}
PREDOMINANT ASSESSMENT AREA: ${station.main_focus}
MARKED DOMAINS (keys): ${final.domains.map((d) => `${d.key} = ${d.name}`).join("; ")}

CANDIDATE INSTRUCTIONS:
${j(station.candidate)}

EXAMINER INFORMATION:
${j(station.examiner)}

MARK SHEET:
${j(station.marking)}

FINAL MARKS (ground truth):
${j({ global_rating: final.global_rating, domains: final.domains.map(({ key, name, score, reason }) => ({ key, name, score, reason })),
      key_steps: final.key_steps, examiner_notes: final.mistakes, unsafe: final.unsafe })}

GUIDELINES this station was written from (the ONLY titles you may cite as "source"):
${guidelines.length ? guidelines.map((g) => `- ${g}`).join("\n") : "(none — every source must be \"\")"}

TIME ANALYSIS (measured by the app):
${j(time)}

TRANSCRIPT (by task):
${transcript}`;
}

// ---- Normalise + enforce ---------------------------------------------------------------

const str = (v: unknown) => (typeof v === "string" ? v.trim() : v == null ? "" : String(v).trim());
const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
/** "OSCE" is never shown — Curion is AMC preparation. */
export const amcWording = (s: string) => s.replace(/\bOSCEs\b/g, "AMC stations").replace(/\bOSCE\b/gi, "AMC");
const clean = (v: unknown, max = 600) => amcWording(str(v)).slice(0, max);

/** True when `quote` is (close to) something the candidate actually said. */
export function saidByCandidate(quote: string, lines: AttemptLine[]): boolean {
  const q = norm(quote.replace(/^["“'‘]|["”'’]$/g, ""));
  if (q.length < 3) return false;
  return lines.some((l) => l.speaker === "candidate" && norm(l.text).includes(q));
}

function matchGuideline(source: string, guidelines: string[]): string {
  const s = norm(source);
  if (!s) return "";
  return guidelines.find((g) => norm(g) === s) ?? guidelines.find((g) => norm(g).includes(s) && s.length >= 12) ?? "";
}

/** True when a lost point is really an observed key step (the marks say it was done). */
function contradictsObservedStep(p: { title: string; missed: string }, final: MarkPass): boolean {
  if (p.title === "") return false;
  const t = norm(p.title);
  return final.key_steps.some((k) => k.observed && (norm(k.text) === t || (t.length >= 12 && norm(k.text).includes(t))));
}

export function normaliseDebrief(raw: Record<string, unknown>, final: MarkPass, lines: AttemptLine[],
                                 guidelines: string[]): Debrief {
  const domainKeys = new Set(final.domains.map((d) => d.key));
  const seen = new Set<string>();
  const lost: LostPoint[] = [];
  for (const r of (Array.isArray(raw.lost_points) ? raw.lost_points : []) as Record<string, unknown>[]) {
    if (!r || typeof r !== "object") continue;
    const domain = str(r.domain);
    const p: LostPoint = {
      domain,
      title: clean(r.title, 90),
      severity: SEVERITIES.includes(r.severity as Severity) ? r.severity as Severity : "minor",
      kind: KINDS.includes(r.kind as LostKind) ? r.kind as LostKind : "not_done",
      missed: clean(r.missed), why: clean(r.why), next_time: clean(r.next_time),
      evidence: clean(r.evidence, 300),
    };
    if (!domainKeys.has(domain) || !p.title || !p.missed) continue;
    if (contradictsObservedStep(p, final)) continue;
    const dedupe = norm(p.title);
    if (seen.has(dedupe)) continue;
    seen.add(dedupe);
    if (p.evidence && !saidByCandidate(p.evidence, lines)) p.evidence = "";
    // A domain scored 6–7 can't hold a major / critical loss (that would contradict its mark).
    const score = final.domains.find((d) => d.key === domain)?.score ?? 0;
    if (score >= 6 && p.severity !== "minor") p.severity = "minor";
    lost.push(p);
  }
  // Station domain order, most severe first, at most 4 per domain.
  const rank = (s: Severity) => SEVERITIES.indexOf(s);
  const ordered = final.domains.flatMap((d) =>
    lost.filter((p) => p.domain === d.key).sort((a, b) => rank(a.severity) - rank(b.severity)).slice(0, 4));

  const fr = raw.fluency as Record<string, unknown> | null | undefined;
  const candidateSaid = lines.some((l) => l.speaker === "candidate");
  let fluency: Fluency | null = null;
  if (fr && typeof fr === "object" && candidateSaid) {
    const rating = Math.round(Number(fr.rating));
    if (Number.isFinite(rating)) {
      fluency = {
        rating: Math.min(7, Math.max(1, rating)),
        strengths: (Array.isArray(fr.strengths) ? fr.strengths : []).map((s) => clean(s, 300)).filter(Boolean).slice(0, 2),
        improve: (Array.isArray(fr.improve) ? fr.improve : []).map((s) => clean(s, 300)).filter(Boolean).slice(0, 2),
        recommendation: clean(fr.recommendation, 400),
        examples: ((Array.isArray(fr.examples) ? fr.examples : []) as Record<string, unknown>[])
          .map((e) => ({ quote: clean(e?.quote, 240), note: clean(e?.note, 240) }))
          .filter((e) => e.quote && saidByCandidate(e.quote, lines)).slice(0, 3),
      };
    }
  }

  const practice: PracticePoint[] = [];
  for (const r of (Array.isArray(raw.australian_practice) ? raw.australian_practice : []) as Record<string, unknown>[]) {
    if (!r || typeof r !== "object" || !AREAS.includes(r.area as PracticeArea)) continue;
    const p: PracticePoint = {
      area: r.area as PracticeArea,
      consideration: clean(r.consideration, 120), expected: clean(r.expected),
      performance: PERFS.includes(r.performance as Performance) ? r.performance as Performance : "partial",
      why: clean(r.why), improve: clean(r.improve), source: matchGuideline(str(r.source), guidelines),
    };
    if (!p.consideration || !p.expected) continue;
    practice.push(p);
    if (practice.length === 5) break;
  }

  return { lost_points: ordered, time_feedback: clean(raw.time_feedback, 700), fluency, australian_practice: practice };
}

export const domainName = (key: string) => DOMAINS[key] ?? key;
