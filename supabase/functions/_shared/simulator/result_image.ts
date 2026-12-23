// =============================================================================
// Result pictures for simulator cases: the prompt that paints a scan (admin side)
// and the stored links (player side). Pure, so it is tested without a network.
// Scans only: an ECG is read from the live monitor and its written result.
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

export const isImageType = (t: unknown): t is string => typeof t === "string" && t in SCAN_STYLES;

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
