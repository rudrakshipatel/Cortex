// =============================================================================
// Cortex — Simulator Case Author (admin)
//
// Turns a short free-text brief ("DKA, resident level") into a COMPLETE
// simulator case in the exact `simulator_cases` shape (intro / truth / rubric),
// using the server-side LLM (the model key never leaves the server). Admin-only.
// The generated case is returned to the admin app for review + save — this
// endpoint never writes to the DB and never auto-publishes.
//
// Body: {
//   brief?: string, url?: string, difficulty?: string, slug?: string,
//   facts?: {                         // pinned facts — used verbatim + enforced
//     name?, age?, sex?, weight?, chief_complaint?, diagnosis?,
//     vitals?: { HR?, BP?, RR?, SpO2?, Temp? },
//     correct_tests?: string,         // comma/newline separated
//     correct_treatments?: string,    // comma/newline separated
//   }
// }
//   Provide a brief, a guideline URL, and/or facts (at least one required).
// Returns: { case: <one case object> }
// =============================================================================

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { buildRouter, serviceClient, type ModelCallLog } from "../_shared/simulator/index.ts";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "Content-Type": "application/json" } });

const AVATARS = Array.from({ length: 11 }, (_, i) => `case-img-${i + 1}`);

const SYSTEM = `You are a senior clinician-educator authoring a high-fidelity simulated patient case for a medical-education app. From the brief you are given, produce ONE complete, clinically accurate case as a single JSON object and NOTHING else — no markdown, no commentary.

The JSON MUST have exactly these top-level keys:
{
  "slug": string,                // UPPER_SNAKE, unique-ish, e.g. "SIM_DKA_01"
  "title": string,              // short, intriguing PRESENTATION title — NEVER the diagnosis or any disease name. Base it on the symptom/story the player first sees, e.g. "Thirsty and Breathless", "Chest Pain in the Morning", "The Sunken Eyes". NEVER "Diabetic Ketoacidosis", "Acute MI", etc. The diagnosis belongs only in truth.diagnosis.
  "difficulty": string,         // "Student" | "Resident" | "Attending" (use the brief)
  "est_minutes": number,        // realistic, 8–20
  "is_published": false,        // ALWAYS false — a human publishes later
  "intro": {                    // SAFE to show the player
    "patient": { "name": string, "age": number, "sex": "male"|"female", "avatar": one of ${JSON.stringify(AVATARS)} },
    "chief_complaint": string,  // ONE clear, coherent sentence stating why they presented — a professional presenting complaint (e.g. "Sudden difficulty speaking with right-sided weakness"; or, when a parent/carer presents, their clear plain words). NEVER garbled, stammered, broken into fragments, or filled with ellipses, even if the patient is aphasic or confused.
    "personality": { "anxiety":"low"|"moderate"|"high", "cooperation":"low"|"moderate"|"high", "talkativeness":"low"|"moderate"|"high", "health_literacy":"low"|"moderate"|"high", "language":"english" },
    "menus": {                  // the on-screen options. Correctness is NOT here.
      "exam": string[],         // body systems to examine (e.g. "General","Cardiovascular",...)
      "investigations": string[],// test names — MUST match the keys used in truth.investigations
      "diagnosis": string[],    // 4 plausible options, INCLUDING the correct one
      "treatment": string[]     // 4 options, INCLUDING the correct one and at least one harmful
    }
  },
  "truth": {                    // SERVER-ONLY ground truth. The AI patient may ONLY say what is here.
    "history": { "onset":string,"location":string,"character":string,"radiation":string,"severity":string,"timing":string,"aggravating":string,"relieving":string },
    "associated_symptoms": string,
    "past_medical_history": string,
    "medications": string,
    "allergies": string,
    "family_history": string,
    "social_history": { "smoking":string,"alcohol":string,"occupation":string },
    "vital_signs": { "HR":string,"BP":string,"RR":string,"SpO2":string,"Temp":string },
    "clinical_scores": { <ScoreName>: string, ... }, // OPTIONAL — only GENERALISED bedside scores that genuinely apply and are stated or clinically expected: "GCS" (e.g. "13 (E3 V4 M6)") for any altered consciousness / neuro / trauma / very unwell patient, "APGAR" (e.g. "6 at 1 min") for neonates at birth, "AVPU", "Pain score" (e.g. "7/10"), "NEWS2" (adults) or "PEWS" (children), "BMI", "Capillary refill" (e.g. "3 s"). NEVER disease-specific scores that hint at the diagnosis (Wells, CURB-65, Centor, CHA2DS2-VASc, Glasgow-Blatchford, Alvarado, etc.). Omit the key entirely if none apply.
    "physical_exam": { <System>: string, ... },   // keys MUST match intro.menus.exam
    "investigations": { <TestName>: string, ... },// keys MUST match intro.menus.investigations
    "diagnosis": string,        // the single correct diagnosis
    "differentials": string[]
  },
  "rubric": {                   // SERVER-ONLY scoring
    "history": { "required": string[] },          // keys from truth.history + the top-level history fields (e.g. "associated_symptoms","past_medical_history","family_history","social_history")
    "exam": { "indicated": string[] },            // systems that SHOULD be examined
    "investigations": { "indicated": string[], "critical": string[], "unnecessary": string[] },
    "treatment": { "appropriate": string[], "harmful": string[] }  // strings copied verbatim from intro.menus.treatment
  }
}

Hard rules:
- Output ONLY the JSON object. No prose, no code fences.
- Every history answer and physical-exam finding is written in a realistic patient/clinician voice and is medically consistent with the correct diagnosis.
- The correct diagnosis appears in intro.menus.diagnosis; the correct treatment appears in intro.menus.treatment; NEVER state the diagnosis inside history/chief_complaint.
- Names/keys must line up across intro.menus, truth, and rubric (same test names, same exam systems, verbatim treatment strings).
- Vital signs and results reflect the actual pathology (e.g. show the abnormal values that define the diagnosis).

The user's input may be a short brief OR a DETAILED CASE SPECIFICATION (demographics, exact vitals, an interview matrix, a list of investigations each with its result, the correct management, distractor tests, contraindicated actions, scoring intent, a gold-standard pathway, etc.). When it is detailed, translate ALL of its specifics faithfully — do not omit, round, or alter anything that is given:
- Use every stated vital exactly (map bp_sys/bp_dia → "BP": "<sys>/<dia> mmHg", temp → "37.8°C", etc.).
- Put every listed investigation into intro.menus.investigations AND truth.investigations WITH the exact result given for it.
- Use the stated correct/primary diagnosis as truth.diagnosis, and the listed differentials as truth.differentials (and among intro.menus.diagnosis).
- rubric.investigations.indicated = the tests it calls indicated/core; .critical = the must-not-miss ones; .unnecessary = the distractors/contraindicated tests it names (e.g. CT, LP, blood cultures).
- rubric.treatment.appropriate = the valid/gold-standard interventions (verbatim among intro.menus.treatment); rubric.treatment.harmful = the contraindicated actions it lists (e.g. hypotonic bolus, anti-motility agents).
- rubric.history.required = the key history domains its interview matrix / communication pitfalls emphasise.
- Map any difficulty tier (e.g. "medical student / intern") to the closest of Student / Resident / Attending.
- For a paediatric case, the person answering is usually the parent — write the history answers in the parent's voice, describing the child.
Then use the SOURCE GUIDELINE to fill in anything the specification leaves unspecified. Never contradict the specification.`;

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok");
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  // ---- Auth: signed-in AND an admin ----------------------------------------
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
  const anon = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_ANON_KEY")!,
    { global: { headers: { Authorization: `Bearer ${token}` } } });
  const { data: userData } = await anon.auth.getUser(token);
  const uid = userData?.user?.id;
  if (!uid) return json({ error: "Please sign in." }, 401);

  const service = serviceClient();
  const { data: adminRow } = await service.from("admins").select("id").eq("id", uid).maybeSingle();
  if (!adminRow) return json({ error: "Admins only." }, 403);

  // ---- Input ---------------------------------------------------------------
  let body: { brief?: string; url?: string; difficulty?: string; slug?: string; facts?: CaseFacts; source_text?: string };
  try { body = await req.json(); } catch { return json({ error: "bad json" }, 400); }
  const brief = (body.brief ?? "").trim();
  const url = (body.url ?? "").trim();
  const providedSource = (body.source_text ?? "").trim();   // e.g. text extracted from an attached PDF
  const facts = body.facts ?? {};
  const factsBlock = factsToPrompt(facts);
  if (!brief && !url && !factsBlock && !providedSource) {
    return json({ error: "Give a brief, a guideline link, a PDF, and/or some case facts." }, 400);
  }

  // Guideline source = attached-PDF text (if any) + fetched page (if any). A failed
  // link fetch is NON-FATAL when we already have PDF text / details / facts.
  let sourceText = providedSource;
  if (url) {
    try {
      const fetched = await fetchGuidelineText(url);
      sourceText = [providedSource, fetched].filter(Boolean).join("\n\n");
    } catch (e) {
      if (!brief && !factsBlock && !providedSource) return json({ error: String((e as Error).message ?? e) }, 422);
      // else: proceed with whatever source we have.
    }
  }
  sourceText = sourceText.slice(0, MAX_SOURCE_CHARS);

  // ---- Generate ------------------------------------------------------------
  const calls: ModelCallLog[] = [];
  const router = buildRouter(Deno.env.get, (log) => calls.push(log));
  const ask = [
    body.difficulty ? `Difficulty: ${body.difficulty}.` : "",
    body.slug ? `Use this slug: ${body.slug}.` : "",
    factsBlock
      ? `PINNED CASE FACTS (authoritative — use these EXACTLY, never contradict them; build the history, examination, and every investigation result to be consistent with them and with the guideline):\n${factsBlock}`
      : "",
    brief ? `Additional notes:\n${brief}` : "",
    sourceText
      ? `SOURCE GUIDELINE (study this and base the rest of the case on it — stay faithful to its clinical facts; if it doesn't specify something, fill it in realistically):\n\n${sourceText}`
      : "",
  ].filter(Boolean).join("\n\n");

  let generated: Record<string, unknown>;
  try {
    const res = await router.run("case_authoring", {
      system: SYSTEM,
      messages: [{ role: "user", content: ask }],
      json: true,
      maxTokens: 16384,
    });
    generated = coerceCase(res.json ?? parseLoose(res.text));
  } catch (e) {
    return json({ error: `The author model failed: ${String(e)}` }, 502);
  }

  const normalized = normalize(generated, body);
  enforceFacts(normalized, facts);                 // pinned facts win over the model
  if (url) {                                        // keep the guideline link on the case (shown in the debrief)
    const intro = (normalized.intro ??= {}) as Record<string, unknown>;
    intro.guidelines = [url];
  }
  const problems = validate(normalized);
  if (problems.length) return json({ error: `Generated case was incomplete: ${problems.join("; ")}` }, 422);

  return json({ case: normalized });
});

// ---- Pinned facts ----------------------------------------------------------

interface CaseFacts {
  name?: string; age?: string | number; sex?: string; weight?: string;
  chief_complaint?: string; diagnosis?: string;
  vitals?: { HR?: string; BP?: string; RR?: string; SpO2?: string; Temp?: string };
  correct_tests?: string | string[]; correct_treatments?: string | string[];
  title?: string; slug?: string;
}

/** Accept a comma/newline string OR an array of strings. */
const asList = (v?: string | string[]): string[] => {
  if (Array.isArray(v)) return v.map((x) => String(x).trim()).filter(Boolean);
  return (v ?? "").split(/[\n,;]+/).map((x) => x.trim()).filter(Boolean);
};

/** Render the provided facts as a readable block for the prompt. */
function factsToPrompt(f: CaseFacts): string {
  const lines: string[] = [];
  if (f.name) lines.push(`- Patient name: ${f.name}`);
  if (f.age !== undefined && `${f.age}`.trim()) lines.push(`- Age: ${f.age}`);
  if (f.sex) lines.push(`- Sex: ${f.sex}`);
  if (f.weight) lines.push(`- Weight: ${f.weight}`);
  if (f.chief_complaint) lines.push(`- Chief complaint: ${f.chief_complaint}`);
  const v = f.vitals ?? {};
  const vit = ["HR", "BP", "RR", "SpO2", "Temp"].map((k) => {
    const val = (v as Record<string, string>)[k];
    return val ? `${k} ${val}` : "";
  }).filter(Boolean).join(", ");
  if (vit) lines.push(`- Vital signs: ${vit}`);
  if (f.diagnosis) lines.push(`- Correct diagnosis: ${f.diagnosis}`);
  const tests = asList(f.correct_tests);
  if (tests.length) lines.push(`- Correct / indicated tests: ${tests.join(", ")}`);
  const tx = asList(f.correct_treatments);
  if (tx.length) lines.push(`- Correct initial treatment: ${tx.join(", ")}`);
  return lines.join("\n");
}

/** After generation, overwrite the case with the pinned facts so the model can
 *  never drift from what the author specified, and make sure the author's
 *  correct answers are the ones the rubric rewards. */
function enforceFacts(c: Record<string, unknown>, f: CaseFacts): void {
  const intro = (c.intro ??= {}) as Record<string, unknown>;
  const patient = (intro.patient ??= {}) as Record<string, unknown>;
  const menus = (intro.menus ??= {}) as Record<string, unknown>;
  const truth = (c.truth ??= {}) as Record<string, unknown>;
  const rubric = (c.rubric ??= {}) as Record<string, unknown>;

  if (f.title) c.title = f.title;
  if (f.slug) c.slug = String(f.slug).toUpperCase().replace(/[^A-Z0-9_]+/g, "_").replace(/^_+|_+$/g, "");
  if (f.name) patient.name = f.name;
  const ageNum = Number(f.age);
  if (f.age !== undefined && `${f.age}`.trim() && Number.isFinite(ageNum)) patient.age = ageNum;
  if (f.sex) patient.sex = String(f.sex).toLowerCase().startsWith("m") ? "male" : "female";
  if (f.weight) patient.weight = f.weight;
  if (f.chief_complaint) intro.chief_complaint = f.chief_complaint;

  if (f.vitals) {
    const vs = (truth.vital_signs ??= {}) as Record<string, string>;
    for (const k of ["HR", "BP", "RR", "SpO2", "Temp"] as const) {
      const val = f.vitals[k];
      if (val && val.trim()) vs[k] = val.trim();
    }
  }

  if (f.diagnosis) {
    truth.diagnosis = f.diagnosis;
    ensureIn(menus, "diagnosis", f.diagnosis, true);
  }

  const tests = asList(f.correct_tests);
  if (tests.length) {
    for (const t of tests) ensureIn(menus, "investigations", t);
    const ri = ((rubric.investigations ??= {}) as Record<string, unknown>);
    ri.indicated = unionList(ri.indicated, tests);
  }

  const tx = asList(f.correct_treatments);
  if (tx.length) {
    for (const t of tx) ensureIn(menus, "treatment", t);
    const rt = ((rubric.treatment ??= {}) as Record<string, unknown>);
    rt.appropriate = unionList(rt.appropriate, tx);
  }
}

/** Ensure `value` is present in menus[key] (an array). `atFront` puts it first. */
function ensureIn(menus: Record<string, unknown>, key: string, value: string, atFront = false): void {
  const arr = Array.isArray(menus[key]) ? (menus[key] as string[]) : [];
  if (!arr.some((x) => x.toLowerCase() === value.toLowerCase())) {
    atFront ? arr.unshift(value) : arr.push(value);
  }
  menus[key] = arr;
}

function unionList(existing: unknown, add: string[]): string[] {
  const base = Array.isArray(existing) ? (existing as string[]) : [];
  const out = [...base];
  for (const v of add) if (!out.some((x) => x.toLowerCase() === v.toLowerCase())) out.push(v);
  return out;
}

// ---- Guideline fetching ----------------------------------------------------

const MAX_SOURCE_CHARS = 40_000;   // enough context, well within the token budget
const FETCH_TIMEOUT_MS = 12_000;

// A realistic desktop-browser identity — many sites 403 a non-browser UA.
const BROWSER_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36";

async function fetchDoc(url: string, headers: Record<string, string>): Promise<Response> {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), FETCH_TIMEOUT_MS);
  try {
    // Follow redirects by hand so a public URL can't bounce us to a private host.
    let current = url;
    for (let hop = 0; hop < 5; hop++) {
      const res = await fetch(current, { redirect: "manual", signal: ctrl.signal, headers });
      const loc = res.status >= 300 && res.status < 400 ? res.headers.get("location") : null;
      if (!loc) return res;
      const next = new URL(loc, current);
      if ((next.protocol !== "http:" && next.protocol !== "https:") || isBlockedHost(next.hostname)) {
        throw new Error("redirect to a blocked address");
      }
      current = next.toString();
    }
    throw new Error("too many redirects");
  } finally {
    clearTimeout(timer);
  }
}

/** Fetch a public guideline and return its readable text. Tries the page directly
 *  with a browser identity; if the site blocks bots (e.g. 403 from a journal), it
 *  falls back to a public reader proxy that renders the page and returns clean
 *  text. Rejects private hosts (SSRF guard). */
async function fetchGuidelineText(raw: string): Promise<string> {
  let u: URL;
  try { u = new URL(raw); } catch { throw new Error("That doesn't look like a valid link."); }
  if (u.protocol !== "http:" && u.protocol !== "https:") throw new Error("Only http/https links are supported.");
  if (isBlockedHost(u.hostname)) throw new Error("That link points to a private address and can't be fetched.");

  // 1) Direct fetch with a browser User-Agent.
  const direct = await tryDirect(u.toString());
  if (direct) return direct;

  // 2) Reader-proxy fallback (bypasses most bot blocks; also handles PDFs / JS pages).
  const viaReader = await tryReader(u.toString());
  if (viaReader) return viaReader;

  throw new Error("The link couldn't be read (the site blocks automated access, even via a reader). Paste the guideline text into Case Details instead.");
}

/** Direct fetch + HTML→text. Returns "" (not throw) so the caller can fall back. */
async function tryDirect(url: string): Promise<string> {
  let res: Response;
  try {
    res = await fetchDoc(url, {
      "User-Agent": BROWSER_UA,
      "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
      "Accept-Language": "en-US,en;q=0.9",
    });
  } catch { return ""; }
  if (!res.ok) return "";
  const ct = (res.headers.get("content-type") ?? "").toLowerCase();
  if (ct.includes("application/pdf") || url.toLowerCase().endsWith(".pdf")) return "";  // let the reader try
  if (ct && !ct.includes("text/html") && !ct.includes("text/plain") && !ct.includes("xhtml")) return "";
  const text = htmlToText(await res.text());
  if (looksBlocked(text) || text.length < 200) return "";  // challenge/login page → try reader
  return text.slice(0, MAX_SOURCE_CHARS);
}

/** Detect bot-challenge / CAPTCHA / login interstitials so we never feed them to the model. */
function looksBlocked(text: string): boolean {
  const t = text.slice(0, 1200).toLowerCase();
  return /just a moment|security verification|performing security verification|verify you are (a )?human|are you a human|enable javascript|captcha|access denied|attention required|cloudflare/.test(t);
}

/** Reader proxy (r.jina.ai) renders the page server-side and returns clean text,
 *  which gets past most 403 bot blocks and JS-only pages. */
async function tryReader(url: string): Promise<string> {
  try {
    const res = await fetchDoc(`https://r.jina.ai/${url}`, { "User-Agent": BROWSER_UA, "Accept": "text/plain" });
    if (!res.ok) return "";
    const text = (await res.text()).trim();
    if (looksBlocked(text) || text.length < 200) return "";
    return text.slice(0, MAX_SOURCE_CHARS);
  } catch { return ""; }
}

/** Block loopback / link-local / private ranges + obvious metadata hosts. */
function isBlockedHost(host: string): boolean {
  const h = host.toLowerCase();
  if (h === "localhost" || h.endsWith(".localhost") || h.endsWith(".internal") || h === "metadata.google.internal") return true;
  if (h === "0.0.0.0" || h === "::1" || h === "[::1]") return true;
  if (h.startsWith("[")) return true;                    // any IPv6 literal (fc00::/7, fe80::, mapped v4…)
  if (/^\d+$/.test(h) || /^0x/i.test(h)) return true;    // decimal / hex IPv4 forms
  const m = h.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/);
  if (m) {
    const [a, b] = [Number(m[1]), Number(m[2])];
    if (a === 127 || a === 10 || a === 0) return true;
    if (a === 169 && b === 254) return true;           // link-local / cloud metadata
    if (a === 192 && b === 168) return true;
    if (a === 172 && b >= 16 && b <= 31) return true;
    if (a === 100 && b >= 64 && b <= 127) return true;  // carrier-grade NAT
  }
  return false;
}

/** Crude but robust HTML → text: drop scripts/styles/nav noise, strip tags,
 *  decode common entities, collapse whitespace. */
function htmlToText(html: string): string {
  let t = html
    .replace(/<script[\s\S]*?<\/script>/gi, " ")
    .replace(/<style[\s\S]*?<\/style>/gi, " ")
    .replace(/<noscript[\s\S]*?<\/noscript>/gi, " ")
    .replace(/<(nav|header|footer|aside)[\s\S]*?<\/\1>/gi, " ")
    .replace(/<!--[\s\S]*?-->/g, " ")
    .replace(/<\/(p|div|li|h[1-6]|tr|br|section|article)>/gi, "\n")
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<[^>]+>/g, " ");
  t = t.replace(/&nbsp;/gi, " ").replace(/&amp;/gi, "&").replace(/&lt;/gi, "<")
       .replace(/&gt;/gi, ">").replace(/&quot;/gi, '"').replace(/&#39;/gi, "'").replace(/&rsquo;/gi, "'");
  return t.replace(/[ \t\f\v]+/g, " ").replace(/\n\s*\n\s*\n+/g, "\n\n").trim();
}

// ---- Helpers ---------------------------------------------------------------

/** Some models wrap JSON in ```fences``` or add stray text — recover the object. */
function parseLoose(text: string): Record<string, unknown> {
  const t = text.trim().replace(/^```(?:json)?/i, "").replace(/```$/i, "").trim();
  try { return JSON.parse(t); } catch { /* fall through */ }
  const start = t.indexOf("{");
  const end = t.lastIndexOf("}");
  if (start >= 0 && end > start) return JSON.parse(t.slice(start, end + 1));
  throw new Error("model did not return JSON");
}

function coerceCase(v: unknown): Record<string, unknown> {
  if (v && typeof v === "object" && !Array.isArray(v)) return v as Record<string, unknown>;
  if (Array.isArray(v) && v[0] && typeof v[0] === "object") return v[0] as Record<string, unknown>;
  throw new Error("model did not return a case object");
}

/** Fill server-managed fields and clamp anything unsafe. Never auto-publishes. */
function normalize(c: Record<string, unknown>, body: { slug?: string; difficulty?: string }): Record<string, unknown> {
  const out = { ...c };
  out.is_published = false;                                    // safety: human publishes
  const title = typeof out.title === "string" && out.title.trim() ? out.title.trim() : "Untitled Case";
  out.title = title;
  const slug = (body.slug ?? (typeof out.slug === "string" ? out.slug : ""))
    .toUpperCase().replace(/[^A-Z0-9_]+/g, "_").replace(/^_+|_+$/g, "");
  out.slug = slug || `SIM_${Date.now()}`;
  if (body.difficulty) out.difficulty = body.difficulty;
  if (typeof out.difficulty !== "string" || !out.difficulty) out.difficulty = "Resident";
  if (typeof out.est_minutes !== "number") out.est_minutes = 12;

  const intro = (out.intro ?? {}) as Record<string, unknown>;
  const patient = (intro.patient ?? {}) as Record<string, unknown>;
  if (typeof patient.avatar !== "string" || !AVATARS.includes(patient.avatar as string)) {
    patient.avatar = AVATARS[Math.floor(Math.random() * AVATARS.length)];
  }
  intro.patient = patient;
  out.intro = intro;
  return out;
}

function validate(c: Record<string, unknown>): string[] {
  const problems: string[] = [];
  const intro = c.intro as Record<string, unknown> | undefined;
  const truth = c.truth as Record<string, unknown> | undefined;
  if (!intro) problems.push("missing intro");
  if (!truth) problems.push("missing truth");
  if (!c.rubric) problems.push("missing rubric");
  if (intro && !(intro.patient as Record<string, unknown>)?.name) problems.push("missing patient name");
  if (intro && !intro.chief_complaint) problems.push("missing chief_complaint");
  if (truth && !truth.diagnosis) problems.push("missing correct diagnosis");
  if (truth && !truth.physical_exam) problems.push("missing physical_exam");
  if (truth && !truth.investigations) problems.push("missing investigations");
  return problems;
}
