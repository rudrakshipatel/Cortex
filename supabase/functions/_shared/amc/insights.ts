// =============================================================================
// Curion — AMC Insights: the personalised learning plan (shared logic).
//
// The numbers (averages, counts, trends) are worked out in the app from the
// player's marked attempts. This file builds what the AI writes on top of them:
// per marked domain, an overview, strengths, areas to improve, recurring
// mistakes, a practice strategy and practice topics.
//
// Evidence comes ONLY from the player's own marked AMC attempts (domain scores
// and reasons, key steps, the debrief's lost points, and — for Approach to
// patient — patient-safety / communication points and unsafe flags). Time
// management is deliberately left out of Insights.
//
// The model must cite the stations (S1 = newest) behind every strength and
// mistake; the code then:
//   • drops anything citing a station that didn't mark that domain,
//   • drops strengths with no positive evidence and weaknesses with no negative
//     evidence in the cited stations,
//   • counts "recurring" itself (distinct stations, at least 2),
//   • drops weaknesses only seen in older stations once a domain has 6+ marked
//     stations (recent performance decides current learning needs),
//   • never shows the word "OSCE".
// =============================================================================

import { DOMAINS } from "./types.ts";
import { amcWording } from "./debrief.ts";

/** Most recent marked attempts the plan reads (older ones add little and cost tokens). */
export const MAX_ATTEMPTS = 40;
/** With this many marked stations in a domain, a weakness must show in the latest few. */
export const RECENT_RULE_MIN = 6;
export const RECENT_WINDOW = 5;

export interface MarkedAttempt {
  id: string;
  started_at: string;
  ended_at: string | null;
  global_rating: number | null;
  result: Record<string, unknown> | null;
}

export interface DomainEntry {
  label: string;               // S1 = newest marked station
  station: string;
  score: number;               // 0 = not attempted, 1–7
  reason: string;
  done: string[];              // key steps observed in this domain
  missed: string[];            // key steps missed in this domain
  lost: { title: string; severity: string; missed: string }[];
  /** Approach to patient only: patient safety + communication. */
  safety?: { area: string; consideration: string; performance: string }[];
  unsafe?: string;
}

export interface DomainEvidence { key: string; name: string; entries: DomainEntry[] }  // entries newest first

export interface Evidence { attempts: number; domains: DomainEvidence[] }

const str = (v: unknown) => (typeof v === "string" ? v.trim() : v == null ? "" : String(v).trim());
const cut = (s: string, n: number) => (s.length > n ? s.slice(0, n - 1).trimEnd() + "…" : s);
const arr = (v: unknown) => (Array.isArray(v) ? v as Record<string, unknown>[] : []);
const when = (a: MarkedAttempt) => Date.parse(a.ended_at ?? a.started_at) || 0;

/** Newest first, marked only, at most MAX_ATTEMPTS. */
export function markedNewestFirst(attempts: MarkedAttempt[]): MarkedAttempt[] {
  return attempts.filter((a) => a.result && (a.global_rating ?? 0) > 0)
    .sort((a, b) => when(b) - when(a)).slice(0, MAX_ATTEMPTS);
}

/** Identifies the set of attempts a plan was built from (a new marked station changes it). */
export async function basisOf(attempts: MarkedAttempt[]): Promise<string> {
  const ids = attempts.map((a) => a.id).sort().join(",");
  const h = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(ids)));
  return `${attempts.length}:` + [...h.slice(0, 8)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** Per-domain evidence, domains in the order of the AMC registry (Approach first),
 *  unknown domains after the domain they follow on their mark sheet. */
/** Not cards of their own: patient safety and communication are part of Approach
 *  to patient (it already carries them), and time management is never in Insights. */
export const FOLDED_OR_EXCLUDED = new Set([
  "patient_safety", "safety", "communication", "communication_skills", "communication_cultural_safety",
  "time_management", "timing", "time",
]);

export function buildEvidence(newestFirst: MarkedAttempt[]): Evidence {
  const byKey = new Map<string, DomainEvidence>();
  const sheets: string[][] = [];
  newestFirst.forEach((a, i) => {
    const label = `S${i + 1}`;
    const r = a.result ?? {};
    const station = str((r.station as Record<string, unknown> | undefined)?.title) || "AMC station";
    const steps = arr(r.key_steps);
    const lost = arr((r.debrief as Record<string, unknown> | undefined)?.lost_points);
    const practice = arr((r.debrief as Record<string, unknown> | undefined)?.australian_practice);
    const unsafe = r.unsafe as Record<string, unknown> | undefined;
    const sheet: string[] = [];
    for (const d of arr(r.domains)) {
      const key = str(d.key);
      if (!key || FOLDED_OR_EXCLUDED.has(key)) continue;
      sheet.push(key);
      const score = Math.max(0, Math.min(7, Math.round(Number(d.score) || 0)));
      const entry: DomainEntry = {
        label, station, score,
        reason: cut(str(d.reason), 320),
        done: steps.filter((k) => str(k.domain) === key && k.observed === true).map((k) => cut(str(k.text), 160)).slice(0, 5),
        missed: steps.filter((k) => str(k.domain) === key && k.observed !== true).map((k) => cut(str(k.text), 160)).slice(0, 5),
        lost: lost.filter((l) => str(l.domain) === key).map((l) => ({
          title: cut(str(l.title), 120), severity: str(l.severity), missed: cut(str(l.missed), 200),
        })).slice(0, 5),
      };
      if (key === "approach") {
        entry.safety = practice.filter((p) => ["patient_safety", "communication_cultural_safety"].includes(str(p.area)))
          .map((p) => ({ area: str(p.area) === "patient_safety" ? "patient safety" : "communication",
                         consideration: cut(str(p.consideration), 200), performance: str(p.performance) })).slice(0, 4);
        if (unsafe?.flag === true) entry.unsafe = cut(str(unsafe.reason) || "Unsafe practice", 200);
      }
      const ev = byKey.get(key) ?? { key, name: str(d.name) || DOMAINS[key] || key, entries: [] };
      ev.entries.push(entry);
      byKey.set(key, ev);
    }
    sheets.push(sheet);
  });
  const order = domainOrder([...byKey.keys()], sheets);
  return { attempts: newestFirst.length, domains: order.map((k) => byKey.get(k)!) };
}

/** Registry order (Approach always first); a domain not in the registry goes right
 *  after the registry domain it follows on a mark sheet, else just before the one
 *  it precedes, else at the end. Mirrors AMCInsightsMath.order in the app. */
export function domainOrder(keys: string[], sheets: string[][]): string[] {
  const reg = Object.keys(DOMAINS);
  const rank = (k: string): number => {
    const i = reg.indexOf(k);
    if (i >= 0) return i;
    for (const s of sheets) {
      const at = s.indexOf(k);
      if (at < 0) continue;
      for (let j = at - 1; j >= 0; j--) { const p = reg.indexOf(s[j]); if (p >= 0) return p + 0.5; }
      // Nothing known before it: just before the next known one, never ahead of Approach.
      for (let j = at + 1; j < s.length; j++) { const p = reg.indexOf(s[j]); if (p >= 0) return Math.max(0.5, p - 0.5); }
    }
    return reg.length;
  };
  return [...keys].sort((a, b) => rank(a) - rank(b) || a.localeCompare(b));
}

// ---- Prompt ------------------------------------------------------------------------------

export const INSIGHTS_SYSTEM = `You are a senior Australian Medical Council (AMC) Clinical Examination examiner and tutor. You write ONE candidate's personalised learning plan from their own marked AMC stations. Always say "AMC station" or "the AMC exam"; never the word "OSCE". Australian English; Australian clinical practice.

The standard is a newly graduated Australian medical student about to start internship. Scores are AMC domain scores: 7 Excellent · 6 Very good · 5 Good · 4 Borderline pass · 3 Borderline fail · 2 Clear fail · 1 Very poor or unsafe · 0 Not attempted.

EVIDENCE: for each marked domain, one entry per station that marked it, newest first (S1 = the candidate's most recent station). Each entry has the domain score, the examiner's reason, key steps done / missed in that domain and the debrief's lost points. Only Approach to patient carries patient-safety and communication points and unsafe flags — fold patient safety and communication into Approach to patient. Never write about time management or timing.

RULES — never break them:
- Use ONLY the evidence. Never invent a station, a question, a finding or a count. Write about what the candidate did, not generic study advice.
- Every strength, area to improve and recurring mistake lists the stations behind it ("stations": ["S1","S4"]). A strength needs stations where it was actually done well; a weakness needs stations where it actually went wrong.
- A recurring mistake is the SAME kind of omission or error in at least 2 different stations (e.g. "medication history not asked" in a headache station and a chest-pain station). Group by meaning, not wording.
- Recent stations decide current learning needs. A weakness seen only in older stations and absent or fixed in the recent ones is resolved: mention the improvement in the overview and do not list it. Never let one unusually poor station define the domain.
- A domain marked in only 1–2 stations is an early read: say so in the overview and list no recurring mistakes.
- Analyse each domain against what that domain marks (e.g. History: structure, presenting complaint, associated symptoms, past / medication / family / social history, red flags; Diagnosis: accuracy, specificity, differentials, justification, dangerous alternatives; Management: immediate steps, treatment, contraindications, escalation, follow-up; Approach to patient: introduction, identity, rapport, explaining, consent, patient-centred and culturally safe communication, patient safety and safety-netting). Never judge a domain on skills it doesn't mark.
- The app already shows the average score, station count and trend: do not restate numbers.
- Short and scannable. No markdown.

Return JSON only:
{
  "domains": [
    {
      "key": string,                       // the domain key exactly as given
      "overview": string,                  // 2–3 sentences: the pattern, what's improving, what holds the score back
      "strengths": [ { "text": string, "stations": [string] } ],                       // 0–3
      "improve": [ { "title": string, "detail": string, "why": string, "how": string, "stations": [string] } ],  // 0–4, most important first
      "recurring": [ { "text": string, "stations": [string] } ],                       // 0–5
      "strategy": [string],                // 2–4 concrete practice steps aimed at THESE weaknesses
      "practice_topics": [string]          // 0–4 station types to practise, e.g. "Chest pain history"
    }
  ]
}`;

export function insightsUser(ev: Evidence): string {
  const doms = ev.domains.map((d) => ({
    key: d.key, name: d.name, stations_marked: d.entries.length,
    entries: d.entries.map((e) => ({
      station: e.label, title: e.station, score: e.score, reason: e.reason,
      ...(e.done.length ? { key_steps_done: e.done } : {}),
      ...(e.missed.length ? { key_steps_missed: e.missed } : {}),
      ...(e.lost.length ? { lost_points: e.lost } : {}),
      ...(e.safety?.length ? { safety_and_communication: e.safety } : {}),
      ...(e.unsafe ? { unsafe: e.unsafe } : {}),
    })),
  }));
  return `MARKED AMC STATIONS: ${ev.attempts} (S1 = most recent)\n\nDOMAINS:\n${JSON.stringify(doms)}`;
}

// ---- Checked output ----------------------------------------------------------------------

export interface PlanItem { text: string; stations: string[] }
export interface PlanImprove { title: string; detail: string; why: string; how: string; stations: string[] }
export interface PlanRecurring { text: string; count: number; stations: string[] }
export interface DomainPlan {
  key: string; name: string; marked: number;
  overview: string; strengths: PlanItem[]; improve: PlanImprove[]; recurring: PlanRecurring[];
  strategy: string[]; practice_topics: string[];
}
export interface Plan { attempts: number; domains: DomainPlan[] }

const positive = (e: DomainEntry) => e.score >= 4 || e.done.length > 0
  || (e.safety ?? []).some((s) => s.performance === "demonstrated");
const negative = (e: DomainEntry) => e.score <= 4 || e.missed.length > 0 || e.lost.length > 0 || !!e.unsafe
  || (e.safety ?? []).some((s) => s.performance !== "demonstrated");
const clean = (s: unknown, n: number) => cut(amcWording(str(s)), n);

export function normalisePlan(raw: Record<string, unknown>, ev: Evidence): Plan {
  const rawByKey = new Map<string, Record<string, unknown>>();
  for (const d of arr(raw.domains)) if (str(d.key)) rawByKey.set(str(d.key), d);

  const domains: DomainPlan[] = [];
  for (const d of ev.domains) {
    const r = rawByKey.get(d.key);
    if (!r) continue;
    const byLabel = new Map(d.entries.map((e) => [e.label, e]));
    const recent = new Set(d.entries.slice(0, RECENT_WINDOW).map((e) => e.label));
    const needsRecent = d.entries.length >= RECENT_RULE_MIN;
    const cited = (v: unknown, ok: (e: DomainEntry) => boolean) =>
      [...new Set((Array.isArray(v) ? v : []).map(str))].filter((l) => { const e = byLabel.get(l); return !!e && ok(e); })
        .sort((a, b) => Number(a.slice(1)) - Number(b.slice(1)));
    const current = (labels: string[]) => !needsRecent || labels.some((l) => recent.has(l));

    const strengths = arr(r.strengths).map((s) => ({ text: clean(s.text, 220), stations: cited(s.stations, positive) }))
      .filter((s) => s.text && s.stations.length).slice(0, 3);
    const improve = arr(r.improve).map((s) => ({
      title: clean(s.title, 90), detail: clean(s.detail, 320), why: clean(s.why, 280), how: clean(s.how, 320),
      stations: cited(s.stations, negative),
    })).filter((s) => s.title && s.stations.length && current(s.stations)).slice(0, 4);
    const early = d.entries.length < 3;
    const recurring = early ? [] : arr(r.recurring).map((s) => {
      const stations = cited(s.stations, negative);
      return { text: clean(s.text, 200), count: stations.length, stations };
    }).filter((s) => s.text && s.count >= 2 && current(s.stations))
      .sort((a, b) => b.count - a.count).slice(0, 5);

    domains.push({
      key: d.key, name: d.name, marked: d.entries.length,
      overview: clean(r.overview, 700),
      strengths, improve, recurring,
      strategy: (Array.isArray(r.strategy) ? r.strategy : []).map((x) => clean(x, 240)).filter(Boolean).slice(0, 4),
      practice_topics: (Array.isArray(r.practice_topics) ? r.practice_topics : []).map((x) => clean(x, 80)).filter(Boolean).slice(0, 4),
    });
  }
  return { attempts: ev.attempts, domains };
}
