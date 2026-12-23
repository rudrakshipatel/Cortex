// =============================================================================
// What the live monitor's ECG shows.
//
// A case says it itself in `truth.monitor_ecg` (written by the Case Studio, editable
// in Curion Admin): the lead where the finding is seen, and the finding. For a case
// without that section it is read from the case's written ECG result, the heart-rate
// wording and the cardiovascular exam.
//
//  - Purely deterministic; no LLM, and nothing here affects scoring or physiology.
//  - The monitor shows one lead. It is the one that shows the main finding: an
//    anterior infarct in V3, an inferior one in II. Only changes in that lead are sent.
//  - Never sends words from the case, so it can't leak the diagnosis as text.
//  - Anything not recognised is a normal sinus rhythm.
// The app side is ECGPattern (Shared/Logic/ECGWaveform.swift) and EcgPattern (Android).
// =============================================================================

export const ECG_LEADS = ["I", "II", "III", "aVR", "aVL", "aVF", "V1", "V2", "V3", "V4", "V5", "V6"] as const;
export const ECG_RHYTHMS = ["sinus", "afib", "flutter", "svt", "vt", "torsades", "vf", "junctional", "paced", "mobitz1", "mobitz2", "complete_block"] as const;
export const ECG_T_WAVES = ["upright", "inverted", "flat", "peaked", "biphasic"] as const;
export const ECG_SIGNS = ["q_waves", "rbbb", "lbbb", "lvh", "rvh", "low_voltage", "pr_depression", "flat_p", "tall_p", "delta_wave",
  "u_wave", "osborn_wave", "ectopic_beats", "electrical_alternans"] as const;

type Lead = typeof ECG_LEADS[number];
type Sign = typeof ECG_SIGNS[number];

export interface EcgPattern {
  lead: Lead;
  rhythm: typeof ECG_RHYTHMS[number];
  /** Intervals in ms, only when they differ from normal. */
  pr_ms?: number;
  qrs_ms?: number;
  qtc_ms?: number;
  /** ST shift in the lead shown, in mm (1 mm = 0.1 mV). Negative = depression. */
  st_mm?: number;
  /** Saddle-shaped elevation (pericarditis). */
  st_shape?: "concave";
  t_wave?: typeof ECG_T_WAVES[number];
  signs?: Sign[];
}

const oneOf = <T extends string>(list: readonly T[], v: unknown): T | undefined =>
  typeof v === "string" ? list.find((x) => x.toLowerCase() === v.trim().toLowerCase()) : undefined;

/** `truth.monitor_ecg`, checked and clamped; undefined when the case has none that is usable. */
export function statedEcg(v: unknown): EcgPattern | undefined {
  if (!v || typeof v !== "object" || Array.isArray(v)) return undefined;
  const o = v as Record<string, unknown>;
  const rhythm = oneOf(ECG_RHYTHMS, o.rhythm), lead = oneOf(ECG_LEADS, o.lead);
  if (!rhythm || !lead) return undefined;
  const num = (k: string, lo: number, hi: number) => {
    const n = typeof o[k] === "number" ? o[k] as number : NaN;
    return Number.isFinite(n) ? Math.min(hi, Math.max(lo, n)) : undefined;
  };
  const signs = Array.isArray(o.signs) ? ECG_SIGNS.filter((s) => (o.signs as unknown[]).includes(s)) : [];
  return compact({
    lead, rhythm,
    pr_ms: num("pr_ms", 80, 400), qrs_ms: num("qrs_ms", 60, 200), qtc_ms: num("qtc_ms", 300, 640),
    st_mm: num("st_mm", -5, 6) || undefined,
    st_shape: o.st_shape === "concave" ? "concave" : undefined,
    t_wave: oneOf(ECG_T_WAVES, o.t_wave), signs,
  });
}

function compact(p: EcgPattern): EcgPattern {
  const out = { ...p };
  if (!out.signs?.length) delete out.signs;
  if (!out.st_mm || out.st_mm < 0) delete out.st_shape;
  for (const k of Object.keys(out) as (keyof EcgPattern)[]) if (out[k] === undefined) delete out[k];
  return out;
}

// ---- Reading a written ECG ---------------------------------------------------

export const ECG_KEY = /\b(ecg|ekg|electrocardio\w*)\b/i;
const NEGATION = /\b(no|not|without|absence of|absent|denies|excludes?|excluded|rules? out|ruled out|never|loss of)\b/i;
/** Words that end a negation inside one sentence ("no fever but AF"). */
const NEGATION_ENDS = /\b(but|however|with|although|except)\b/gi;

/** Sentences, keeping decimals such as "3.5 mm" whole. */
function sentences(text: string): string[] {
  return text.split(/[.;](?=\s|$)|\n/).map((s) => s.trim()).filter(Boolean);
}

type Found = { sentence: string; index: number; match: string };

/** Matches of `re` in `text` that the sentence does not negate. */
function affirmed(text: string, re: RegExp): Found[] {
  const out: Found[] = [];
  const g = new RegExp(re.source, re.flags.includes("g") ? re.flags : re.flags + "g");
  for (const sentence of sentences(text)) {
    for (const m of sentence.matchAll(g)) {
      let before = sentence.slice(0, m.index);
      const ends = [...before.matchAll(NEGATION_ENDS)];
      if (ends.length) before = before.slice(ends[ends.length - 1].index! + ends[ends.length - 1][0].length);
      // "no X, Y or Z" covers the list; "absence of P waves, …" covers only its own item.
      before = before.replace(/\b(absence of|absent|loss of)\b[^,]*,/gi, "");
      if (!NEGATION.test(before)) out.push({ sentence, index: m.index!, match: m[0] });
    }
  }
  return out;
}
const says = (text: string, re: RegExp) => affirmed(text, re).length > 0;

const REGIONS: [RegExp, Lead[]][] = [
  [/\binferior\b/i, ["II", "III", "aVF"]],
  [/\banteroseptal\b/i, ["V1", "V2", "V3", "V4"]],
  [/\banterolateral\b/i, ["V3", "V4", "V5", "V6", "I", "aVL"]],
  [/\bseptal\b/i, ["V1", "V2"]],
  [/\banterior\b/i, ["V2", "V3", "V4"]],
  [/\bhigh lateral\b/i, ["I", "aVL"]],
  [/\blateral\b/i, ["V5", "V6", "I", "aVL"]],
  [/\bright precordial\b/i, ["V1", "V2", "V3"]],
  [/\bprecordial\b/i, ["V1", "V2", "V3", "V4", "V5", "V6"]],
];
const ALL = new Set<Lead>(ECG_LEADS);

/** The leads some words name; null when they name none (a general finding). */
function leadsIn(where: string): Set<Lead> | null {
  const out = new Set<Lead>();
  if (/\b(widespread|diffuse|global|all leads|generali[sz]ed|throughout)\b/i.test(where)) return ALL;
  for (const m of where.matchAll(/\bV\s?([1-6])\s*(?:-|–|—|to|through)\s*V?\s?([1-6])\b/gi))
    for (let i = Number(m[1]); i <= Number(m[2]); i++) out.add(`V${i}` as Lead);
  for (const m of where.matchAll(/\b(V\s?[1-6]|aV[RLF]|III|II|I)\b/g)) out.add(m[1].replace(/\s/, "") as Lead);
  // Named leads are exact; a region ("anterior") is only used when there are none.
  if (!out.size) for (const [re, leads] of REGIONS) if (re.test(where)) { leads.forEach((l) => out.add(l)); break; }
  return out.size ? out : null;
}

/** Leads for a finding: named after it, else before it, else none. */
function whereIs(f: Found, from = 0, to = f.sentence.length): Set<Lead> | null {
  const before = f.sentence.slice(from, f.index), after = f.sentence.slice(f.index + f.match.length, to);
  if (/\b(widespread|diffuse)\b/i.test(before)) return ALL;
  return leadsIn(after) ?? leadsIn(before);
}

function rhythmFrom(text: string): EcgPattern["rhythm"] | undefined {
  if (says(text, /\bventricular fibrillation\b/i) || says(text, /\bVF\b/)) return "vf";
  if (says(text, /\btorsades?\b|\bpolymorphic (ventricular tachycardia|VT)\b/i)) return "torsades";
  if (says(text, /\b(third|3rd)[- ]degree\b|\bcomplete (heart|AV|atrioventricular) block\b/i)) return "complete_block";
  if (says(text, /\bmobitz\s*(type\s*)?(II|2)\b/i)) return "mobitz2";
  if (says(text, /\bmobitz\s*(type\s*)?(I|1)\b|\bwenckebach\b/i)) return "mobitz1";
  // "Supraventricular" has no word boundary before "ventricular", so it isn't caught here.
  if (says(text, /\b(ventricular|broad[- ]complex|wide[- ]complex) tachycardia\b/i) || says(text, /\bVT\b/)) return "vt";
  if (says(text, /\birregularly irregular\b|\batrial fibrillation\b|\bfibrillatory\b/i)
      || says(text, /\b(AF|AFib)\b/)) return "afib";
  if (says(text, /\batrial flutter\b|\bflutter waves?\b|\bsaw-?tooth\b/i)) return "flutter";
  if (says(text, /\bsupraventricular tachycardia\b|\bAVN?RT\b/i) || says(text, /\bP?SVT\b/)) return "svt";
  if (says(text, /\b(ventricular|dual[- ]chamber)?\s*paced\b|\bpacing spikes?\b|\bpacemaker rhythm\b/i)) return "paced";
  if (says(text, /\bjunctional\b/i)) return "junctional";
  if (says(text, /\bsinus\b/i)) return "sinus";
  return undefined;
}

type TWave = NonNullable<EcgPattern["t_wave"]>;
/** One finding and the leads it is in (null = not said, so any lead). */
type Finding = { leads: Set<Lead> | null; st?: number; concave?: boolean; t?: TWave; sign?: Sign };

function findingsFrom(text: string): Finding[] {
  const out: Finding[] = [];
  // ST changes. Each mention owns the words around it, up to the next mention.
  const st = affirmed(text, /\bST(?:[- ]?segment)?(?:[- ]T(?:[- ]wave)?)?(?:\s+wave)?[\s-]+(elevations?|depressions?)\b|\b(elevated|depressed) ST(?:[- ]segments?)?\b/i);
  st.forEach((m, i) => {
    const prev = i > 0 && st[i - 1].sentence === m.sentence ? st[i - 1].index + st[i - 1].match.length : 0;
    const next = i + 1 < st.length && st[i + 1].sentence === m.sentence ? st[i + 1].index : m.sentence.length;
    const words = m.sentence.slice(prev, next), up = /elev/i.test(m.match);
    const mm = words.match(/(\d+(?:\.\d+)?)(?:\s*(?:-|–|to)\s*(\d+(?:\.\d+)?))?\s*mm\b/i);
    const stated = mm ? (Number(mm[1]) + Number(mm[2] ?? mm[1])) / 2 : undefined;
    const size = Math.min(up ? 6 : 5, stated ?? (up ? 2 : 1));
    out.push({ leads: whereIs(m, prev, next), st: up ? size : -size, concave: up && /\b(concave|saddle)/i.test(m.sentence) });
  });

  const t = (re: RegExp, wave: TWave) => affirmed(text, re).forEach((m) => out.push({ leads: whereIs(m), t: wave }));
  t(/\b(peaked|tented|tall tented|hyperacute)\b[^.;]{0,30}\bT[- ]?waves?\b/i, "peaked");
  t(/\bbiphasic T[- ]?waves?\b/i, "biphasic");
  t(/\bT[- ]?waves?\s+inversions?\b|\b(deeply )?inverted\s+T[- ]?waves?\b/i, "inverted");
  t(/\bT[- ]?waves?\s+flattening\b|\bflat(?:tened)?\s+T[- ]?waves?\b|\bnon-?specific ST(?: and |[- ])T[- ]?wave changes\b/i, "flat");

  const sign = (re: RegExp, s: Sign, leads?: Lead[]) =>
    affirmed(text, re).slice(0, 1).forEach((m) => out.push({ leads: leads ? new Set(leads) : whereIs(m), sign: s }));
  sign(/\b(patholog\w+|deep|significant|new) Q[- ]?waves?\b|\bQS (complex\w*|waves?|pattern)\b/i, "q_waves");
  // Bundle branch block and hypertrophy show in every lead; these are where they are read.
  sign(/\bright bundle[- ]branch block\b|\bRBBB\b/i, "rbbb", ["V1"]);
  sign(/\bleft bundle[- ]branch block\b|\bLBBB\b/i, "lbbb", ["V6"]);
  sign(/\b(left ventricular hypertrophy|LVH)\b/i, "lvh", ["V5"]);
  sign(/\b(right ventricular hypertrophy|RVH)\b/i, "rvh", ["V1"]);
  sign(/\bdelta waves?\b|\bpre-?excitation\b/i, "delta_wave");
  sign(/\b(U[- ]waves?)\b/, "u_wave");
  sign(/\bOsborn\b|\bJ[- ]waves?\b/i, "osborn_wave");
  sign(/\bPR(?:[- ]?segment)?[\s-]+depression\b/i, "pr_depression");
  sign(/\blow[- ]voltage\b/i, "low_voltage");
  sign(/\bflat(?:tened)? P[- ]?waves?\b|\b(loss|absence|absent) (of )?P[- ]?waves?\b/i, "flat_p");
  sign(/\b(tall|peaked) P[- ]?waves?\b|\bP pulmonale\b/i, "tall_p");
  sign(/\belectrical alternans\b/i, "electrical_alternans");
  sign(/\b(premature ventricular|ventricular (premature|ectopic))\b|\bPVCs?\b/i, "ectopic_beats");
  return out;
}

/** Where each lead is preferred when a finding is in several. */
const PREFER: Lead[] = ["II", "V3", "V2", "V5", "V4", "V1", "V6", "I", "aVL", "aVF", "III", "aVR"];
const pick = (leads: Set<Lead> | null): Lead => (leads && PREFER.find((l) => leads.has(l))) || "II";

/** The lead that shows the main finding: ST elevation, then depression, T waves, the rest. */
function mainLead(findings: Finding[]): Lead {
  const rank = (f: Finding) => (f.st ?? 0) > 0 ? 100 + f.st! : f.st ? 50 - f.st : f.t && f.t !== "flat" ? 40 : f.sign === "q_waves" ? 30 : f.sign ? 20 : 10;
  const located = findings.filter((f) => f.leads);
  return located.length ? pick(located.reduce((a, b) => rank(b) > rank(a) ? b : a).leads) : "II";
}

function shapeFrom(text: string): Omit<EcgPattern, "rhythm"> {
  const findings = findingsFrom(text), lead = mainLead(findings);
  const out: Omit<EcgPattern, "rhythm"> = { lead };
  // Seen in every lead, wherever they are best read.
  const everywhere: Sign[] = ["rbbb", "lbbb", "lvh", "rvh", "low_voltage", "delta_wave", "electrical_alternans", "ectopic_beats", "pr_depression", "flat_p", "tall_p"];
  const signs = new Set<Sign>();
  for (const f of findings) {
    if (f.sign && (everywhere.includes(f.sign) || !f.leads || f.leads.has(lead))) signs.add(f.sign);
    if (f.leads && !f.leads.has(lead)) continue;
    if (f.st !== undefined && out.st_mm === undefined) { out.st_mm = f.st; if (f.concave) out.st_shape = "concave"; }
    if (f.t && !out.t_wave) out.t_wave = f.t;
  }
  out.signs = ECG_SIGNS.filter((s) => signs.has(s));

  const ms = (re: RegExp) => { const m = affirmed(text, re)[0]?.match.match(/(\d{2,3})\s*ms/); return m ? Number(m[1]) : undefined; };
  const pr = ms(/\bPR(?: interval)?\b[^.;]{0,30}?(\d{3})\s*ms\b/i);
  if (pr !== undefined && pr > 200) out.pr_ms = Math.min(400, pr);
  else if (says(text, /\b(first|1st)[- ]degree\b|\bprolonged PR\b/i)) out.pr_ms = 240;
  const qrs = ms(/\bQRS\b[^.;]{0,30}?(\d{2,3})\s*ms\b/i);
  if (qrs !== undefined && qrs >= 120) out.qrs_ms = Math.min(200, qrs);
  else if (says(text, /\b(wide|widened|broad) QRS\b|\bQRS widening\b/i)) out.qrs_ms = 140;
  const qtc = ms(/\bQTc?\b[^.;]{0,30}?(\d{3})\s*ms\b/i);
  if (qtc !== undefined && qtc > 460) out.qtc_ms = Math.min(640, qtc);
  else if (says(text, /\bprolonged QTc?\b|\bQTc?(?: interval)?(?: is)? prolong(?:ed|ation)\b|\blong QT\b/i)) out.qtc_ms = 520;
  return out;
}

/** Whether the case's ECG is abnormal: anything the monitor draws, or a fast or slow sinus rhythm. */
export function ecgIsAbnormal(rawTruth: Record<string, unknown>, result: string): boolean {
  const { lead: _lead, rhythm, ...changes } = extractEcgPattern(rawTruth);
  return rhythm !== "sinus" || Object.keys(changes).length > 0
    || says(result, /\btachycardi[ac]\b|\bbradycardi[ac]\b/i);
}

/** What the monitor draws for a stored case. */
export function extractEcgPattern(rawTruth: Record<string, unknown>): EcgPattern {
  const stated = statedEcg(rawTruth.monitor_ecg);
  if (stated) return stated;
  const str = (v: unknown) => (typeof v === "string" ? v : v == null ? "" : JSON.stringify(v));
  const obj = (v: unknown) => (v && typeof v === "object" ? v as Record<string, unknown> : {});

  const ecg = Object.entries(obj(rawTruth.investigations))
    .filter(([k]) => ECG_KEY.test(k)).map(([, v]) => str(v)).join(". ");
  const hr = Object.entries(obj(rawTruth.vital_signs))
    .filter(([k]) => /^(hr|pulse|heart\s*rate)$/i.test(k.trim())).map(([, v]) => str(v)).join(". ");
  const exam = Object.entries(obj(rawTruth.physical_exam))
    .filter(([k]) => /cardi|heart|vital/i.test(k)).map(([, v]) => str(v)).join(". ");

  // The ECG itself decides; the pulse and examination only fill in when it is silent.
  const rhythm = rhythmFrom(ecg) ?? rhythmFrom(hr) ?? rhythmFrom(exam)
    ?? rhythmFrom(str(rawTruth.diagnosis)) ?? "sinus";
  const shape = shapeFrom(ecg);
  // These rhythms have no fixed PR interval or P wave to draw.
  if (rhythm !== "sinus") {
    delete shape.pr_ms;
    shape.signs = shape.signs?.filter((s) => s !== "pr_depression" && s !== "flat_p" && s !== "tall_p");
  }
  return compact({ ...shape, rhythm });
}
