// =============================================================================
// Result pictures for simulator cases (admin side): the prompt for a scan, and
// the drawing data for a 12-lead ECG. Pure, so it is tested without a network.
//
// An image model can't draw a correct 12-lead ECG (wrong leads, impossible beats),
// so an ECG's description is turned into measurements and Curion Admin draws the
// trace itself, to scale. Everything else is painted from the description.
// =============================================================================

export const SCAN_STYLES: Record<string, string> = {
  xray: "A single plain radiograph (X-ray) as shown on a hospital PACS viewer: greyscale, bone white, air black, realistic exposure and fine film grain",
  ct: "A single CT slice as shown on a hospital PACS viewer: greyscale, correct window for the region, realistic CT noise and resolution",
  mri: "A single MRI slice as shown on a hospital PACS viewer: greyscale, contrast true to the stated sequence, realistic MRI texture",
  ultrasound: "A single ultrasound frame as saved from the machine: greyscale speckle inside a fan-shaped or rectangular sector on black, realistic shadowing and gain, colour only if Doppler is described",
  angiogram: "A single digital subtraction angiography frame: greyscale, contrast-filled vessels dark on a pale even background",
  mammogram: "A single mammogram view: greyscale on black, realistic breast tissue texture and compression",
  nuclear: "A single nuclear medicine scan image: realistic count noise and low resolution, in the usual colour or grey scale for the tracer",
};

export const isImageType = (t: unknown): t is string => t === "ecg" || (typeof t === "string" && t in SCAN_STYLES);

export function scanPrompt(o: { type: string; name: string; description: string; age?: number; sex?: string }): string {
  const who = [o.age && o.age > 0 ? `${o.age}-year-old` : "", o.sex === "male" || o.sex === "female" ? o.sex : ""].filter(Boolean).join(" ");
  return [
    `${SCAN_STYLES[o.type]}.`,
    `Investigation: ${o.name.trim().slice(0, 160)}${who ? `, ${who} patient` : ""}.`,
    `It must show exactly this, with every finding on the stated side and at the stated site and size:\n${o.description.trim().slice(0, 4000)}`,
    "Radiological convention: the patient's right is on the left of the picture for frontal and axial views. Anatomically correct, one image only, filling the frame, on black.",
    "Do not add any abnormality that isn't described. No text, letters, numbers, labels, arrows, circles, measurements, logos, side markers, borders or patient details anywhere.",
  ].join("\n\n");
}

// ---- ECG --------------------------------------------------------------------

export const LEADS = ["I", "II", "III", "aVR", "aVL", "aVF", "V1", "V2", "V3", "V4", "V5", "V6"] as const;
const RHYTHMS = ["sinus", "afib", "flutter", "svt", "vt", "mobitz1", "mobitz2", "complete_block"];
const T_WAVES = ["upright", "inverted", "flat", "peaked", "biphasic"];

export interface Ecg12 {
  rhythm: string; rate: number;
  pr_ms?: number; qrs_ms?: number; qtc_ms?: number; axis_deg?: number;
  bundle: "none" | "rbbb" | "lbbb";
  lvh: boolean; rvh: boolean; low_voltage: boolean; pr_depression: boolean;
  /** Only the leads that differ from normal. */
  leads: Record<string, { st_mm?: number; concave?: boolean; t?: string; q?: boolean }>;
  /** Findings in the description the drawing can't show; the admin is told. */
  not_drawn: string[];
}

export const ECG_SYSTEM = `You turn a written 12-lead ECG description into measurements for a program that draws the trace.
Return only JSON:
{"rhythm": one of ${JSON.stringify(RHYTHMS)}, "rate": ventricular beats per minute,
 "pr_ms": number|null, "qrs_ms": number|null, "qtc_ms": number|null, "axis_deg": number|null,
 "bundle": "none"|"rbbb"|"lbbb", "lvh": bool, "rvh": bool, "low_voltage": bool, "pr_depression": bool,
 "leads": {"<lead>": {"st_mm": number, "concave": bool, "t": one of ${JSON.stringify(T_WAVES)}, "q": bool}},
 "not_drawn": [string]}
Rules:
- Use only what the description says. What it doesn't mention is normal: leave it null, false, or out of "leads".
- Leads are ${LEADS.join(", ")}. Expand groups: inferior = II, III, aVF; lateral = I, aVL, V5, V6; septal = V1, V2; anterior = V3, V4; precordial = V1 to V6.
- st_mm: elevation positive, depression negative, in mm at the J point. If no size is given use 2 for elevation and -1.5 for depression. Include reciprocal changes that are described.
- "concave" true only for upward-concave (saddle-shaped) ST elevation.
- "t" is how the T wave looks in that lead on paper. Hyperacute counts as peaked. aVR is normally inverted: leave it out unless described.
- "q" true only for pathological Q waves (or QS complexes).
- For a rate range use the middle. Sinus tachycardia, bradycardia and arrhythmia are "sinus"; first-degree block is "sinus" with its pr_ms.
- "not_drawn": short phrases for any finding this format can't express (for example delta waves, pacing spikes, ectopic beats, U or J waves, electrical alternans, Brugada pattern). Empty list if none.`;

/** The model's answer, checked and clamped to what the drawing accepts. */
export function normaliseEcg12(raw: unknown): Ecg12 {
  const o = (raw && typeof raw === "object" && !Array.isArray(raw) ? raw : {}) as Record<string, unknown>;
  if (!RHYTHMS.includes(String(o.rhythm))) throw new Error("no usable rhythm");
  const num = (v: unknown, lo: number, hi: number) =>
    typeof v === "number" && Number.isFinite(v) ? Math.min(hi, Math.max(lo, v)) : undefined;
  const rate = num(o.rate, 25, 230);
  if (rate === undefined) throw new Error("no usable rate");
  const leads: Ecg12["leads"] = {};
  const given = (o.leads && typeof o.leads === "object" ? o.leads : {}) as Record<string, unknown>;
  for (const [name, v] of Object.entries(given)) {
    const lead = LEADS.find((l) => l.toLowerCase() === name.trim().toLowerCase());
    if (!lead || !v || typeof v !== "object") continue;
    const l = v as Record<string, unknown>;
    const st = num(l.st_mm, -6, 10);
    const entry: Ecg12["leads"][string] = {};
    if (st) { entry.st_mm = st; if (l.concave === true) entry.concave = true; }
    if (T_WAVES.includes(String(l.t))) entry.t = String(l.t);
    if (l.q === true) entry.q = true;
    if (Object.keys(entry).length) leads[lead] = entry;
  }
  return {
    rhythm: String(o.rhythm), rate,
    pr_ms: num(o.pr_ms, 80, 400), qrs_ms: num(o.qrs_ms, 60, 200), qtc_ms: num(o.qtc_ms, 300, 640), axis_deg: num(o.axis_deg, -180, 180),
    bundle: o.bundle === "rbbb" || o.bundle === "lbbb" ? o.bundle : "none",
    lvh: o.lvh === true, rvh: o.rvh === true, low_voltage: o.low_voltage === true, pr_depression: o.pr_depression === true,
    leads,
    not_drawn: (Array.isArray(o.not_drawn) ? o.not_drawn : []).filter((s): s is string => typeof s === "string" && !!s.trim())
      .map((s) => s.trim().slice(0, 120)).slice(0, 8),
  };
}

// ---- Player side --------------------------------------------------------------

/** truth.investigation_images → the picture for each investigation, by lower-cased name. */
export function resultImages(rawTruth: Record<string, unknown>): Map<string, { url: string; type: string }> {
  const out = new Map<string, { url: string; type: string }>();
  for (const v of Array.isArray(rawTruth.investigation_images) ? rawTruth.investigation_images : []) {
    const i = (v ?? {}) as Record<string, unknown>;
    if (typeof i.investigation !== "string" || typeof i.url !== "string" || !/^https:\/\//.test(i.url)) continue;
    out.set(i.investigation.trim().toLowerCase(), { url: i.url, type: isImageType(i.type) ? i.type : "" });
  }
  return out;
}
