// =============================================================================
// Clinical scores for the live monitor.
//
// Pulls GENERALISED bedside scores the case already states (GCS, APGAR, AVPU,
// pain score, NEWS2 / PEWS / MEWS, BMI, capillary refill) out of the stored case
// so the app can show them under the Live Monitor. Sources, in priority order:
//   1. truth.clinical_scores  { "GCS": "13 (E3 V4 M6)", "APGAR": "7 at 1 min", … }
//   2. extra keys in truth.vital_signs (e.g. "GCS": "14")
//   3. mentions inside truth.physical_exam text (e.g. "GCS 13 (E3 V4 M6 …)")
// Disease-specific scores (Wells, CURB-65, Centor, CHA₂DS₂-VASc, …) are NEVER
// surfaced — they would hint at the diagnosis. Only the allow-list below passes.
// =============================================================================

export interface ClinicalScore {
  name: string;      // canonical display name, e.g. "GCS"
  value: string;     // headline value, e.g. "13"
  max?: number;      // scale maximum when it has one (GCS 15, APGAR 10, pain 10)
  detail?: string;   // breakdown / context, e.g. "E3 V4 M6", "at 1 min"
}

interface Canon { name: string; max?: number; match: RegExp }

/** Allow-listed generalised scores (key matching for clinical_scores / vital_signs). */
const CANON: Canon[] = [
  { name: "GCS", max: 15, match: /^(gcs|glasgow(\s*coma)?(\s*scale|\s*score)?)$/i },
  { name: "APGAR", max: 10, match: /^apgar(\s*score)?$/i },
  { name: "AVPU", match: /^avpu$/i },
  { name: "Pain score", max: 10, match: /^(pain(\s*score)?|nrs|vas)$/i },
  { name: "NEWS2", match: /^news\s*2?(\s*score)?$/i },
  { name: "PEWS", match: /^pews(\s*score)?$/i },
  { name: "MEWS", match: /^mews(\s*score)?$/i },
  { name: "BMI", match: /^bmi$/i },
  { name: "Capillary refill", match: /^(crt|cap(illary)?\s*refill(\s*time)?)$/i },
];

const STANDARD_VITALS = /^(hr|bp|rr|spo2|temp|pulse|heart\s*rate|resp(iratory)?\s*rate|sats?)$/i;

function canonFor(key: string): Canon | undefined {
  return CANON.find((c) => c.match.test(key.trim()));
}

/** "E3 V4 M6" (any spacing) → { total, detail }. */
function gcsComponents(s: string): { total: number; detail: string } | null {
  const m = s.match(/E\s*(\d)\s*,?\s*V\s*(\d|T)\s*,?\s*M\s*(\d)/i);
  if (!m) return null;
  const e = Number(m[1]), v = m[2].toUpperCase() === "T" ? 1 : Number(m[2]), mo = Number(m[3]);
  return { total: e + v + mo, detail: `E${m[1]} V${m[2].toUpperCase()} M${m[3]}` };
}

/** Normalise one authored score value into a ClinicalScore. */
function normalise(c: Canon, raw: string): ClinicalScore | null {
  const text = raw.trim();
  if (!text) return null;
  if (c.name === "GCS") {
    const comp = gcsComponents(text);
    const n = text.match(/\b(\d{1,2})\b(?!\s*min)/);
    const total = n && Number(n[1]) >= 3 && Number(n[1]) <= 15 && !/^E/i.test(text) ? Number(n[1]) : comp?.total;
    if (total === undefined) return null;
    return { name: "GCS", value: String(total), max: 15, detail: comp?.detail };
  }
  if (c.name === "APGAR") {
    const n = text.match(/\b(\d{1,2})\b/);
    if (!n) return null;
    const at = text.match(/(\d+)\s*min/i);
    return { name: "APGAR", value: n[1], max: 10, detail: at ? `at ${at[1]} min` : undefined };
  }
  if (c.name === "AVPU") {
    const m = text.match(/\b(alert|voice|pain|unresponsive|[AVPU])\b/i);
    if (!m) return null;
    const word = { a: "Alert", v: "Voice", p: "Pain", u: "Unresponsive" }[m[1][0].toLowerCase() as "a" | "v" | "p" | "u"];
    return { name: "AVPU", value: m[1].length === 1 ? m[1].toUpperCase() : word[0], detail: word };
  }
  if (c.name === "Pain score") {
    const n = text.match(/\b(\d{1,2})\b/);
    return n ? { name: "Pain score", value: n[1], max: 10 } : null;
  }
  if (c.name === "BMI") {
    const n = text.match(/\d+(\.\d+)?/);
    return n ? { name: "BMI", value: n[0], detail: "kg/m²" } : null;
  }
  if (c.name === "Capillary refill") {
    const n = text.match(/[<>]?\s*\d+(\.\d+)?/);
    return n ? { name: "Capillary refill", value: n[0].replace(/\s+/g, ""), detail: "seconds" } : null;
  }
  // NEWS2 / PEWS / MEWS — a single integer.
  const n = text.match(/\b(\d{1,2})\b/);
  return n ? { name: c.name, value: n[1] } : null;
}

/** Find allow-listed scores mentioned in free text (physical-exam prose). */
function scanText(text: string): ClinicalScore[] {
  const out: ClinicalScore[] = [];
  const gcs = text.match(/\bGCS\b[^.;]{0,40}/i);
  if (gcs) {
    const s = normalise(CANON[0], gcs[0].replace(/^GCS\s*(score)?\s*(of|:|=|-)?/i, ""));
    if (s) out.push(s);
  }
  const apgar = text.match(/\bAPGARs?\b[^.;]{0,40}/i);
  if (apgar) { const s = normalise(CANON[1], apgar[0].replace(/^APGARs?\s*(score)?\s*(of|:|=)?/i, "")); if (s) out.push(s); }
  const avpu = text.match(/\bAVPU\s*(?:[:=\-]|is|of)?\s*(alert|voice|pain|unresponsive|[AVPU])\b/i);
  if (avpu) { const s = normalise(CANON[2], avpu[1]); if (s) out.push(s); }
  const pain = text.match(/\bpain\s*(?:score)?\s*(?:of|:|=)?\s*(\d{1,2})\s*\/\s*10/i);
  if (pain) out.push({ name: "Pain score", value: pain[1], max: 10 });
  for (const [re, name] of [[/\bNEWS\s*2?\s*(?:score)?\s*(?:of|:|=)?\s*(\d{1,2})\b/i, "NEWS2"], [/\bPEWS\s*(?:score)?\s*(?:of|:|=)?\s*(\d{1,2})\b/i, "PEWS"]] as const) {
    const m = text.match(re);
    if (m) out.push({ name, value: m[1] });
  }
  return out;
}

/** All generalised scores the stored case states, de-duplicated by name. */
export function extractClinicalScores(rawTruth: Record<string, unknown>): ClinicalScore[] {
  const byName = new Map<string, ClinicalScore>();
  const add = (s: ClinicalScore | null) => { if (s && !byName.has(s.name)) byName.set(s.name, s); };
  const str = (v: unknown) => (typeof v === "string" ? v : typeof v === "number" ? String(v) : "");

  const explicit = rawTruth.clinical_scores as Record<string, unknown> | undefined;
  if (explicit && typeof explicit === "object") {
    for (const [k, v] of Object.entries(explicit)) { const c = canonFor(k); if (c) add(normalise(c, str(v))); }
  }
  const vitals = rawTruth.vital_signs as Record<string, unknown> | undefined;
  if (vitals && typeof vitals === "object") {
    for (const [k, v] of Object.entries(vitals)) {
      if (STANDARD_VITALS.test(k)) continue;
      const c = canonFor(k);
      if (c) add(normalise(c, str(v)));
    }
  }
  const exam = rawTruth.physical_exam as Record<string, unknown> | undefined;
  if (exam && typeof exam === "object") {
    for (const v of Object.values(exam)) for (const s of scanText(str(v))) add(s);
  }
  // Stable, clinically sensible order.
  const order = CANON.map((c) => c.name);
  return [...byName.values()].sort((a, b) => order.indexOf(a.name) - order.indexOf(b.name));
}
