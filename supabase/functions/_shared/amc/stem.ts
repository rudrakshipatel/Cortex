// =============================================================================
// Curion — AMC station builder: read the FIRST note photo (the question page:
// candidate information with the tasks listed under it) and pre-fill the
// builder — the scenario, the tasks in order and their times. The admin checks
// and edits everything before generating. AMC-only; no simulator knowledge.
// =============================================================================

import { BUILT_IN_TASKS, DISCIPLINES, MAIN_FOCUS } from "./types.ts";

export const STATION_SECONDS = 480;
/** Usual AMC times when the page doesn't print them. */
export const DEFAULT_SECONDS: Record<string, number> = { history: 240 };
const FALLBACK_SECONDS = 120;

export const STEM_SYSTEM = `You read the FIRST page of an AMC clinical examination station that an admin photographed from their own notes. The page shows the candidate information (the case stem) and, under it, the tasks the candidate must do.

Return ONLY JSON:
{
  "scenario": string,
  "discipline": "medicine" | "surgery" | "womens_health" | "paediatrics" | "mental_health",
  "main_focus": "history_taking" | "examination" | "diagnostic_formulation" | "management_counselling",
  "tasks": [ { "type": string, "instruction": string, "minutes": number | null } ]
}

scenario — the candidate information exactly as the candidate should read it during reading time: the setting, who the patient is, why they are here and anything else the page gives the candidate. Write it yourself in clear Australian English (second person is fine: "You are a GP…"). Keep every fact the page gives; add nothing — no findings, no results, no history the page doesn't state. NEVER name, suggest or hint at the diagnosis. Do not include the task list in the scenario.

tasks — one entry per task listed on the page, in the page's order. "type" is one of:
  history — take a history from the patient
  ask_examiner — ask the examiner for the physical examination findings
  describe_exam — tell the examiner what examination you would do / perform the examination
  explain_investigation — interpret / explain an investigation (ECG, X-ray, bloods, image) to the examiner
  diagnosis — give the most likely diagnosis and differentials (to the patient or the examiner — keep whichever the page says in the instruction)
  management — outline the management plan to the examiner
  counselling — explain / counsel / educate the patient
  or one of the admin's own task keys if one fits better (listed below when there are any).
"instruction" — the task as written on the page (tidy the wording, keep the meaning).
"minutes" — ONLY if the page states the time for that task; otherwise null.

discipline / main_focus — your best judgement from the page (the admin can change them).
Never use the word "OSCE".`;

export interface StemTask { type: string; label: string; instruction: string; seconds: number }
export interface StemResult {
  scenario: string;
  discipline: string | null;
  main_focus: string | null;
  tasks: StemTask[];
  notes: string[];
}

const str = (v: unknown) => (typeof v === "string" ? v.trim() : "");

/** Map a task the model returned onto a known type (built-in or the admin's own). */
export function taskType(rawType: string, instruction: string, custom: { key: string; label: string }[] = []): string {
  const t = rawType.toLowerCase().trim();
  if (BUILT_IN_TASKS[t] || custom.some((c) => c.key === t)) return t;
  const s = `${t} ${instruction}`.toLowerCase();
  if (/(ecg|x-?ray|ct|mri|ultrasound|blood|result|investigation|interpret|image)/.test(s)) return "explain_investigation";
  if (/(ask the examiner|findings)/.test(s)) return "ask_examiner";
  if (/(examin)/.test(s)) return "describe_exam";
  if (/(counsel|educat|advise|reassur|(explain|discuss|talk)\b.*\b(to|with) the (patient|parent|mother|father|carer))/.test(s)) return "counselling";
  if (/(diagnos|differential)/.test(s)) return "diagnosis";
  if (/(manag|treat|plan)/.test(s)) return "management";
  if (/(history)/.test(s)) return "history";
  return "diagnosis";
}

const roundHalf = (sec: number) => Math.round(sec / 30) * 30;

/** Fit the times to exactly 8:00 (30-second steps, ≥ 1 min each). Extra time goes to
 *  History (or the first task); missing time comes off the longest tasks. */
export function fitTimes(tasks: StemTask[], notes: string[]): void {
  if (!tasks.length) return;
  const total = () => tasks.reduce((s, t) => s + t.seconds, 0);
  const before = total();
  if (before === STATION_SECONDS) return;
  let diff = STATION_SECONDS - before;
  if (diff > 0) {
    const target = tasks.find((t) => t.type === "history") ?? tasks[0];
    target.seconds += diff;
  } else {
    while (diff < 0) {
      const longest = [...tasks].sort((a, b) => b.seconds - a.seconds)[0];
      if (longest.seconds <= 60) break;
      longest.seconds -= 30; diff += 30;
    }
  }
  const after = total();
  const mmss = (s: number) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
  notes.push(after === STATION_SECONDS
    ? `The times added up to ${mmss(before)}, so they were adjusted to fit 8:00 — check them.`
    : `The tasks can't fit in 8:00 (${mmss(after)}) — remove or shorten one.`);
}

export function normaliseStem(raw: Record<string, unknown>, custom: { key: string; label: string }[] = []): StemResult {
  const notes: string[] = [];
  const scenario = str(raw.scenario).slice(0, 3000);
  const discipline = DISCIPLINES.includes(str(raw.discipline) as typeof DISCIPLINES[number]) ? str(raw.discipline) : null;
  const main_focus = MAIN_FOCUS.includes(str(raw.main_focus) as typeof MAIN_FOCUS[number]) ? str(raw.main_focus) : null;
  const rawTasks = Array.isArray(raw.tasks) ? raw.tasks as Record<string, unknown>[] : [];
  let printed = 0;
  const tasks: StemTask[] = rawTasks.slice(0, 6).map((t) => {
    const instruction = str(t.instruction).slice(0, 400);
    const type = taskType(str(t.type), instruction, custom);
    const label = BUILT_IN_TASKS[type]?.label ?? custom.find((c) => c.key === type)?.label ?? "Task";
    const m = Number(t.minutes);
    const fromPage = Number.isFinite(m) && m >= 1 && m <= 8;
    if (fromPage) printed++;
    const seconds = fromPage ? Math.max(60, roundHalf(m * 60)) : (DEFAULT_SECONDS[type] ?? FALLBACK_SECONDS);
    return { type, label, instruction, seconds };
  });
  if (!scenario) notes.push("Couldn't read the case from the first photo — type the scenario.");
  if (!tasks.length) notes.push("Couldn't find the tasks on the first photo — add them from the task bar.");
  else if (printed === 0) notes.push("The page doesn't print the times, so the usual ones are set (History 4 min, other tasks 2 min).");
  fitTimes(tasks, notes);
  return { scenario, discipline, main_focus, tasks, notes };
}
