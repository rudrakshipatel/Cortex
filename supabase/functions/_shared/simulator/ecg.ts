// =============================================================================
// ECG pattern for the live monitor.
//
// The bedside monitor shows lead II. This reads the ECG the case already states
// (its ECG result, the heart-rate wording, the cardiovascular exam) and turns it
// into a small drawing instruction, so an atrial fibrillation case shows atrial
// fibrillation and everyone else shows a clean sinus rhythm at their own rate.
//
//  - Purely deterministic; no LLM, and nothing here affects scoring or physiology.
//  - Only what lead II would show: changes the case places in other leads
//    (e.g. "peaked T waves in V3-V5") are NOT drawn.
//  - Never sends words from the case, so it can't leak the diagnosis as text.
//  - Anything not recognised is a normal sinus rhythm.
// =============================================================================

export type EcgRhythm =
  | "sinus" | "afib" | "flutter" | "svt" | "vt"
  | "mobitz1" | "mobitz2" | "complete_block";

export interface EcgPattern {
  rhythm: EcgRhythm;
  /** PR interval in ms, only when it is abnormal (first-degree block). */
  prMs?: number;
  /** QRS duration in ms, only when it is wide (bundle branch block, …). */
  qrsMs?: number;
  /** ST shift in lead II, in mm (1 mm = 0.1 mV). Negative = depression. */
  stMm?: number;
  /** Concave ("saddle") ST elevation with a depressed PR segment: pericarditis. */
  concaveSt?: boolean;
  prDepressed?: boolean;
  tWave?: "peaked" | "flat" | "inverted";
  lowVoltage?: boolean;
  longQt?: boolean;
}

const ECG_KEY = /\b(ecg|ekg|electrocardio\w*)\b/i;
const NEGATION = /\b(no|not|without|absence of|absent|denies|excludes?|excluded|rules? out|ruled out|never|loss of)\b/i;
/** Words that end a negation inside one sentence ("no fever but AF"). */
const NEGATION_ENDS = /\b(but|however|with|although|except)\b/gi;

/** Sentences, keeping decimals such as "3.5 mm" whole. */
function sentences(text: string): string[] {
  return text.split(/[.;](?=\s|$)|\n/).map((s) => s.trim()).filter(Boolean);
}

/** Matches of `re` in `text` that the sentence does not negate. */
function affirmed(text: string, re: RegExp): { sentence: string; index: number; match: string }[] {
  const out: { sentence: string; index: number; match: string }[] = [];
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

/** Does a finding described by `where` show in lead II?
 *  Named leads decide; with no leads named it is taken as general. */
function inLeadTwo(where: string): boolean {
  if (/\bII\b|\blead\s*2\b/i.test(where)) return true;
  if (/\b(inferior|widespread|diffuse|global|all leads|generali[sz]ed)\b/i.test(where)) return true;
  if (/\bV\s?[1-9]\b|\baV[RLF]\b|\bleads?\b|\b(anterior|anteroseptal|septal|lateral|posterior|precordial)\b/i.test(where)) return false;
  return true;
}

function rhythmFrom(text: string): EcgRhythm | undefined {
  if (says(text, /\b(third|3rd)[- ]degree\b|\bcomplete (heart|AV|atrioventricular) block\b/i)) return "complete_block";
  if (says(text, /\bmobitz\s*(type\s*)?(II|2)\b/i)) return "mobitz2";
  if (says(text, /\bmobitz\s*(type\s*)?(I|1)\b|\bwenckebach\b/i)) return "mobitz1";
  if (says(text, /\b(ventricular|broad[- ]complex|wide[- ]complex) tachycardia\b/i) || says(text, /\bVT\b/)) return "vt";
  if (says(text, /\birregularly irregular\b|\batrial fibrillation\b|\bfibrillatory\b/i)
      || says(text, /\b(AF|AFib)\b/)) return "afib";
  if (says(text, /\batrial flutter\b|\bflutter waves?\b|\bsaw-?tooth\b/i)) return "flutter";
  if (says(text, /\bsupraventricular tachycardia\b|\bAVN?RT\b/i) || says(text, /\bP?SVT\b/)) return "svt";
  if (says(text, /\bsinus\b/i)) return "sinus";
  return undefined;
}

/** ST shift, P/T/QRS shape as lead II would show them. */
function shapeFrom(text: string): Omit<EcgPattern, "rhythm"> {
  const out: Omit<EcgPattern, "rhythm"> = {};

  // ST changes. Each mention owns the words around it, up to the next mention.
  const st = affirmed(text, /\bST(?:[- ]?segment)?(?:[- ]T(?:[- ]wave)?)?(?:\s+wave)?[\s-]+(elevations?|depressions?)\b/i);
  for (let i = 0; i < st.length; i++) {
    const m = st[i];
    const prev = i > 0 && st[i - 1].sentence === m.sentence ? st[i - 1].index + st[i - 1].match.length : 0;
    const next = i + 1 < st.length && st[i + 1].sentence === m.sentence ? st[i + 1].index : m.sentence.length;
    const before = m.sentence.slice(prev, m.index), after = m.sentence.slice(m.index + m.match.length, next);
    // Leads named after the finding describe it; words before it add "widespread" etc.
    const where = /\bII\b|\bV\s?[1-9]\b|\baV[RLF]\b/i.test(after) && !/\b(widespread|diffuse)\b/i.test(before) ? after : `${before} ${after}`;
    if (!inLeadTwo(where)) continue;
    const up = /elev/i.test(m.match);
    const mm = `${before} ${after}`.match(/(\d+(?:\.\d+)?)(?:\s*(?:-|–|to)\s*(\d+(?:\.\d+)?))?\s*mm\b/i);
    const stated = mm ? (Number(mm[1]) + Number(mm[2] ?? mm[1])) / 2 : undefined;
    const size = Math.min(4, stated ?? (up ? 2 : 1));
    if (out.stMm === undefined) {
      out.stMm = up ? size : -size;
      if (up && /\b(concave|saddle)/i.test(m.sentence)) out.concaveSt = true;
    }
  }
  if (affirmed(text, /\bPR(?:[- ]?segment)?[\s-]+depression\b/i).some((m) => inLeadTwo(m.sentence))) out.prDepressed = true;

  const leadTwo = (re: RegExp) => affirmed(text, re).some((m) => inLeadTwo(m.sentence));
  if (leadTwo(/\b(peaked|tented|tall tented|hyperacute)\b[^.;]{0,30}\bT[- ]?waves?\b/i)) out.tWave = "peaked";
  else if (leadTwo(/\bT[- ]?waves?\s+inversions?\b|\binverted\s+T[- ]?waves?\b/i)) out.tWave = "inverted";
  else if (leadTwo(/\bT[- ]?waves?\s+flattening\b|\bflat(?:tened)?\s+T[- ]?waves?\b|\bnon-?specific ST(?: and |[- ])T[- ]?wave changes\b/i)) out.tWave = "flat";

  if (says(text, /\blow[- ]voltage\b/i)) out.lowVoltage = true;
  if (says(text, /\bprolonged QTc?\b|\bQTc?(?: interval)?(?: is)? prolong(?:ed|ation)\b|\blong QT\b/i)) out.longQt = true;

  // First-degree block / a stated long PR.
  const pr = affirmed(text, /\bPR(?: interval)?\b[^.;]{0,30}?(\d{3})\s*ms\b/i)[0]?.match.match(/(\d{3})\s*ms/);
  const prMs = pr ? Number(pr[1]) : undefined;
  if (prMs !== undefined && prMs > 200) out.prMs = Math.min(400, prMs);
  else if (says(text, /\b(first|1st)[- ]degree\b|\bprolonged PR\b/i)) out.prMs = 240;

  // Wide QRS.
  const qrs = affirmed(text, /\bQRS\b[^.;]{0,30}?(\d{2,3})\s*ms\b/i)[0]?.match.match(/(\d{2,3})\s*ms/);
  const qrsMs = qrs ? Number(qrs[1]) : undefined;
  if (qrsMs !== undefined && qrsMs >= 120) out.qrsMs = Math.min(200, qrsMs);
  else if (says(text, /\bbundle[- ]branch block\b|\b[LR]BBB\b|\b(wide|widened|broad) QRS\b|\bQRS widening\b/i)) out.qrsMs = 140;

  return out;
}

/** The lead II pattern for a stored case. */
export function extractEcgPattern(rawTruth: Record<string, unknown>): EcgPattern {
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
  // These rhythms have no fixed PR interval to draw.
  if (rhythm !== "sinus") { delete shape.prMs; delete shape.prDepressed; }
  return { rhythm, ...shape };
}
