// =============================================================================
// Which of the case's pictured tests a player's order means.
//
// Players order from the app's catalogue ("12-lead ECG", "CT Head"); a case names its
// tests its own way ("12-Lead Electrocardiogram", "Non-Contrast Head CT Scan"). Without
// this the order would get an inferred result and the case's picture would never show.
//
// Cautious on purpose: the kind of test, the body part and any special technique must
// agree. When unsure it returns null and the order is answered as it always was.
// =============================================================================

/** What kind of picture a test gives, from its name. Same rules as imageTypeFor() in the
 *  Case Studio (packages/case-schema/src/simulator/images.ts) and SimResultImages.swift. */
export function imageTypeFor(name: string): string | null {
  const n = name.toLowerCase();
  if (/biops|aspirat|centesis|\bfna\b|guided|endoscop|colonoscop|\bercp\b/.test(n)) return null;
  if (/\becg\b|\bekg\b|electrocardio/.test(n)) return "ecg";
  if (/mammogra|tomosynthesis/.test(n)) return "mammogram";
  if (/\bpet\b|\bspect\b|scintigra|\braiu\b|\bhida\b|\bv\/?q\b|bone scan|thyroid scan/.test(n)) return "nuclear";
  if (/\bmri\b|\bmra\b|\bmrv\b|\bmrcp\b|magnetic resonance/.test(n)) return "mri";
  if (/\bct(a|p|pa|v|e|u)?\b|computed tomogra/.test(n)) return "ct";
  if (/ultraso|sonogra|\bus\b|\busg\b|\bpocus\b|\bfast\b|\btvus\b|echocardio|\becho\b|\btte\b|\btee\b|doppler|duplex/.test(n)) return "ultrasound";
  if (/x-?\s?rays?\b|radiogra|\bcxr\b|\baxr\b|\bkub\b|barium|skeletal survey/.test(n)) return "xray";
  if (/angiogra|venogra/.test(n)) return "angiogram";
  return null;
}

const REGIONS: [string, RegExp][] = [
  ["head", /\bhead\b|brain|crani|skull|cerebr/],
  ["neck", /\bneck\b|carotid/],
  ["thyroid", /thyroid/],
  ["spine", /\bspin|vertebr|lumbar|lumbosacral|cervical/],
  ["chest", /chest|thorax|\bcxr\b|\blungs?\b|pulmonary|\bctpa\b|\bv\/?q\b|ventilation/],
  ["heart", /echocardio|\becho\b|\btte\b|\btee\b|cardiac|coronary|\bheart\b/],
  ["breast", /breast|mammogra|tomosynthesis/],
  ["abdomen", /abdom|\baxr\b|\bruq\b|right upper quadrant|liver|hepat|gallbladder|biliary|\bmrcp\b|pancrea|\bap\b.*contrast/],
  ["urinary", /\bkub\b|renal|kidney|urinary|ureter|urogra/],
  ["pelvis", /pelvi|transvaginal|\btvus\b|uter(us|ine)|ovar/],
  ["fast", /\bfast\b/],
  ["scrotum", /scrot|testic|testis/],
  ["prostate", /prostat/],
  ["pregnancy", /obstetric|fetal|foetal/],
  ["veins", /venous|\bdvt\b|leg doppler/],
  ["limb", /limb|extremit|\bhands?\b|wrist|elbow|shoulder|\bhips?\b|knee|ankle|\bfoot\b|\bfeet\b|femur|tibia|forearm|humer|finger|\btoes?\b|\blegs?\b|\barms?\b/],
  ["swallow", /swallow|esophag|oesophag/],
  ["meal", /barium meal|upper gi/],
  ["enema", /enema|lower gi/],
  ["body", /whole[- ]?body|skeletal survey|bone scan/],
];

/** Techniques that make it a different test: both names must have them, or neither. */
const TECHNIQUES = [
  /angiogra|\bcta\b|\bctpa\b|\bmra\b|venogra|\bmrv\b|\bctv\b/,
  /aort|dissection/,
  /stress|exercise|holter|ambulatory|event record/,
  /right[- ]sided|posterior lead/,
  /repeat|serial|follow[- ]?up|post[- ](treatment|op|procedure|cardioversion|pci)/,
  /transo?esophageal|\btee\b/,
];

/** Details that may be left out, but may not disagree. */
const DETAILS: RegExp[][] = [
  [/\bleft\b/, /\bright\b(?! upper)/, /bilateral|\bboth\b/],
  [/cervical/, /thoracic/, /lumbar|lumbosacral/],
  [/\bhands?\b|finger/, /wrist/, /elbow|forearm/, /shoulder|humer/, /\bhips?\b|femur/, /knee|tibia/, /ankle/, /\bfoot\b|\bfeet\b|\btoes?\b/],
  [/non[- ]?contrast|without (iv )?contrast|unenhanced|\bplain\b/, /(?<!non[- ]?)(?<!without )(?<!without iv )contrast|gadolinium/],
];

const regions = (n: string) => REGIONS.filter(([, re]) => re.test(n)).map(([r]) => r);

function disagree(a: string, b: string): boolean {
  return DETAILS.some((group) => {
    const x = group.map((re) => re.test(a)), y = group.map((re) => re.test(b));
    return x.some(Boolean) && y.some(Boolean) && !x.some((v, i) => v && y[i]);
  });
}

/** The pictured test an order means, or null. `pictured` are names from the case. */
export function matchPictured(ordered: string, pictured: string[]): string | null {
  const want = ordered.trim().toLowerCase();
  const same = pictured.find((p) => p.trim().toLowerCase() === want);
  if (same) return same;
  const type = imageTypeFor(want);
  if (!type) return null;
  const candidates = pictured.filter((p) => imageTypeFor(p) === type);
  const where = regions(want);
  const words = new Set(want.split(/[^a-z0-9]+/).filter(Boolean));
  const scored = candidates.flatMap((p) => {
    const n = p.toLowerCase();
    if (TECHNIQUES.some((re) => re.test(want) !== re.test(n)) || disagree(want, n)) return [];
    if (type === "ecg") return [{ p, score: 0, n }];
    const there = regions(n), shared = where.filter((r) => there.includes(r)).length;
    // "MRI" with no body part means the case's MRI only when there is just one.
    if (!shared && !(where.length === 0 && candidates.length === 1)) return [];
    return [{ p, n, score: shared * 10 - (where.length + there.length - 2 * shared) }];
  }).map((c) => ({ ...c, score: c.score + c.n.split(/[^a-z0-9]+/).filter((w) => words.has(w)).length / 100 }));
  scored.sort((a, b) => b.score - a.score);
  return scored[0]?.p ?? null;
}
