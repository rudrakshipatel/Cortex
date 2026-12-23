// =============================================================================
// Cortex Simulation Engine — Deno Runtime Wiring
//
// The only Deno/Supabase-specific module. It reads API keys from server-side
// secrets (never shipped to the client), assembles the Model Router, and
// provides a Supabase-backed SimStore. Keeping this separate keeps the engine,
// router, state and deterministic layers pure and unit-testable.
// =============================================================================

import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

import { defaultRoleConfig, ModelRouter, type ProviderRegistry, type ModelCallLog } from "./model_router.ts";
import {
  OpenAITextProvider, GeminiTextProvider, AnthropicTextProvider,
  OpenAISttProvider, OpenAITtsProvider,
  DeepgramSttProvider, DeepgramTtsProvider,
  ElevenLabsSttProvider, ElevenLabsTtsProvider,
} from "./providers.ts";
import type { SimStore, LoadedCase } from "./store.ts";
import { logEvent } from "../log.ts";
import { createPatientState, type PatientState, type VitalSigns, type ExamFinding, type InvestigationResult, type Sex } from "./patient_state.ts";
import type { SimEvent } from "./events.ts";
import type { CaseTruth } from "./deterministic.ts";
import { extractClinicalScores } from "./scores.ts";
import { ECG_KEY, ecgIsAbnormal, extractEcgPattern } from "./ecg.ts";
import { resultImages } from "./result_image.ts";
import { parentHistorian } from "./historian.ts";
import { caseRubricFromStored, type CaseRubric } from "./scoring.ts";

type Env = (k: string) => string | undefined;
const denoEnv: Env = (k) => Deno.env.get(k);

// ---- Model Router assembly -------------------------------------------------

export function buildProviderRegistry(env: Env = denoEnv): ProviderRegistry {
  const openai = env("OPENAI_API_KEY");
  const gemini = env("GEMINI_API_KEY");
  const anthropic = env("ANTHROPIC_API_KEY");
  const deepgram = env("DEEPGRAM_API_KEY");
  const elevenlabs = env("ELEVENLABS_API_KEY");
  return {
    text: {
      ...(openai ? { openai: new OpenAITextProvider(openai) } : {}),
      ...(gemini ? { gemini: new GeminiTextProvider(gemini) } : {}),
      ...(anthropic ? { anthropic: new AnthropicTextProvider(anthropic) } : {}),
    },
    // Voice cascade: ElevenLabs Scribe (STT) + ElevenLabs Flash (TTS). Deepgram /
    // OpenAI stay registered as env-selectable fallbacks but are no longer the default.
    stt: {
      ...(elevenlabs ? { elevenlabs: new ElevenLabsSttProvider(elevenlabs) } : {}),
      ...(deepgram ? { deepgram: new DeepgramSttProvider(deepgram) } : {}),
      ...(openai ? { openai: new OpenAISttProvider(openai) } : {}),
    },
    tts: {
      ...(elevenlabs ? { elevenlabs: new ElevenLabsTtsProvider(elevenlabs) } : {}),
      ...(deepgram ? { deepgram: new DeepgramTtsProvider(deepgram) } : {}),
      ...(openai ? { openai: new OpenAITtsProvider(openai) } : {}),
    },
  };
}

export function buildRouter(env: Env = denoEnv, onCall?: (log: ModelCallLog) => void): ModelRouter {
  return new ModelRouter(defaultRoleConfig(env), buildProviderRegistry(env), onCall);
}

/** ElevenLabs premade voice ids by gender (from the ElevenLabs voice list), used
 *  only to keep a mis-filed id out of the wrong pool. */
const KNOWN_FEMALE_VOICES = new Set([
  "hpp4J3VqNfWAUOO0d1Us", // Bella
  "EXAVITQu4vr4xnSDxMaL", // Sarah
  "FGY2WhTYpPnrIDTdsKH5", // Laura
  "Xb7hH8MSUJpSbSDYk0k2", // Alice
  "XrExE9yKIg1WjnnlVkGX", // Matilda
  "cgSgspJ2msm6clMCkdW9", // Jessica
  "pFZP5JQG7iQjIQuC4Bku", // Lily
  "9BWtsMINqrJLrRacOk9x", // Aria
  "XB0fDUnXU5powFXDhCwa", // Charlotte
  "21m00Tcm4TlvDq8ikWAM", // Rachel
]);
const KNOWN_MALE_VOICES = new Set([
  "CwhRBWXzGAHq8TQ4Fs17", // Roger
  "IKne3meq5aSn9XLyUdCD", // Charlie
  "JBFqnCBsd6RMkjVDRZzb", // George
  "N2lVS1w4EtoT3dr4eOWO", // Callum
  "SOYHLrjzK2X1ezoPC6cr", // Harry
  "TX3LPaxmHKxFdv7VOQHJ", // Liam
  "bIHbv24MWmeRgasZH58o", // Will
  "cjVigY5qzO86Huf0OWal", // Eric
  "iP95p4xoKVk53GoZ742B", // Chris
  "nPczCjzI2devNBz1zQrb", // Brian
  "onwK4e9ZLuTAKqWW03F9", // Daniel
  "pNInz6obpgDQGcFmaJgB", // Adam
  "pqHfZKP75CvOlQylNhV4", // Bill
  "7XkX76XEW6r4fDrg7o7e", // David
]);

/** Choose a sex/age-appropriate TTS voice from env-configured pools so different
 *  patients get different voices. Pools are comma-separated voice ids:
 *    SIM_TTS_VOICES_MALE, SIM_TTS_VOICES_FEMALE, SIM_TTS_VOICES_CHILD
 *  (child is used for age < 13 when that pool is set). The pick is DETERMINISTIC
 *  from `seed` (the encounter id) so one patient keeps the same voice across every
 *  turn of the encounter. Returns undefined when no pool applies, leaving the
 *  router's configured default voice untouched (so the Deepgram default is safe).
 *  Provider-agnostic: put ids matching whatever TTS provider is active. */
export function pickPatientVoice(
  opts: { sex?: string; age?: number; seed: string },
  env: Env = denoEnv,
): string | undefined {
  const parse = (k: string) => (env(k) ?? "").split(",").map((s) => s.trim()).filter(Boolean);
  // Guard against a mis-filed voice: a known female voice is never used for a man
  // and a known male voice never for a woman, whatever the env lists say.
  const male = parse("SIM_TTS_VOICES_MALE").filter((v) => !KNOWN_FEMALE_VOICES.has(v));
  const female = parse("SIM_TTS_VOICES_FEMALE").filter((v) => !KNOWN_MALE_VOICES.has(v));
  const child = parse("SIM_TTS_VOICES_CHILD");

  // Normalise the sex so a male patient never slips into the mixed pool (and so
  // picks up a female voice): accept "Male"/"M"/"man"/"boy", "Female"/"F"/"woman"
  // /"girl", etc. — not just the exact lowercase "male"/"female".
  const sex = (opts.sex ?? "").trim().toLowerCase();
  const isMale = sex[0] === "m" || sex === "boy";
  const isFemale = sex[0] === "f" || sex[0] === "w" || sex === "girl";

  let pool: string[] = [];
  if (child.length && typeof opts.age === "number" && opts.age > 0 && opts.age < 13) pool = child;
  else if (isMale) pool = male;
  else if (isFemale) pool = female;
  if (!pool.length && !isMale && !isFemale) pool = [...male, ...female];  // only truly unknown/other sex falls back to mixed
  if (!pool.length) return undefined;              // no pool applies (or none configured) → keep the router default

  // Stable hash of the seed → index, so the voice is consistent per encounter.
  let h = 0;
  for (let i = 0; i < opts.seed.length; i++) h = (h * 31 + opts.seed.charCodeAt(i)) >>> 0;
  return pool[h % pool.length];
}

/** The identity of whoever is actually speaking in the encounter: the patient, or
 *  (for a young child / infant) the accompanying parent inferred from the complaint.
 *  A case naming the father uses a father; otherwise the mother is the historian. */
export function presenterIdentity(state: PatientState): { sex?: string; age?: number } {
  const age = typeof state.demographics?.age === "number" ? state.demographics.age : undefined;
  const t = (state.presentingComplaint ?? "").toLowerCase();
  const youngChild = (typeof age === "number" && age > 0 && age < 13) ||
    ["baby", "infant", "newborn", "neonate", "toddler", "preschool",
     "months old", "month old", "month-old", "week-old", "weeks-old", "day-old"].some((w) => t.includes(w));
  const cannotSpeak = ["unconscious", "unrespons", "obtunded", "comatose", " coma",
    "altered mental", "altered conscious", "reduced conscious", "gcs ", "cannot speak",
    "unable to speak", "non-verbal", "nonverbal", "aphas", "found down", "found collapsed",
    "brought in unconscious", "unarousable"].some((w) => t.includes(w));
  if (!youngChild && !cannotSpeak) return { sex: state.demographics?.sex, age };

  if (youngChild) {
    // The historian is a PARENT: whichever one the case says brought the child /
    // is giving the history (see historian.ts), else the mother.
    return { sex: parentHistorian(state.presentingComplaint ?? "") === "father" ? "male" : "female", age: 38 };
  }
  // An adult who can't give their own history → an accompanying relative. Infer the
  // relative's gender only from an unambiguous spouse word, else leave it generic.
  const wife = t.includes("wife"), husband = t.includes("husband");
  const sex = (wife && !husband) ? "female" : (husband && !wife) ? "male" : undefined;
  return { sex, age: 38 };
}

/** Apply {@link pickPatientVoice} to a router's TTS spec in place (no-op when no
 *  pool applies). Call after buildRouter + loading the patient state. */
export function applyPatientVoice(router: ModelRouter, state: PatientState, env: Env = denoEnv): void {
  // Who actually SPEAKS: for a young child the historian is the accompanying parent
  // (an adult), not the child — so the voice is the mother's (or father's, if the
  // case names one), matching the parent avatar the client shows.
  const speaker = presenterIdentity(state);
  const voice = pickPatientVoice(
    // Seed by the CASE id (not the encounter) so one character always keeps the
    // same fixed voice, every time anyone plays that case.
    { sex: speaker.sex, age: speaker.age, seed: state.caseId || state.encounterId },
    env,
  );
  if (!voice) return;
  const tts = router.spec("tts");
  // Deepgram selects the voice through the model id (e.g. "aura-2-apollo-en");
  // ElevenLabs (and the others) use the dedicated voice field.
  if (tts.provider === "deepgram") tts.model = voice;
  else tts.voice = voice;
}

// ---- Supabase-backed store -------------------------------------------------

export function serviceClient(env: Env = denoEnv): SupabaseClient {
  return createClient(env("SUPABASE_URL")!, env("SUPABASE_SERVICE_ROLE_KEY")!);
}

/** Another request saved this encounter's state after we loaded it. */
export class StateConflictError extends Error {
  constructor(encounterId: string) { super(`state_conflict: encounter ${encounterId} was updated concurrently`); }
}

const missingFn = (e: { code?: string; message?: string }) =>
  e.code === "PGRST202" || e.code === "42883" || /could not find the function/i.test(e.message ?? "");

export class SupabaseSimStore implements SimStore {
  /** state version per encounter as last loaded/saved (optimistic concurrency). */
  private readonly versions = new Map<string, number>();

  constructor(private readonly db: SupabaseClient, private readonly ctx: { requestId?: string } = {}) {}

  async loadCase(caseId: string): Promise<LoadedCase | null> {
    const { data, error } = await this.db.from("simulator_cases").select("id, truth").eq("id", caseId).maybeSingle();
    if (error) throw new Error(`loadCase failed: ${error.message}`);
    if (!data) return null;
    return { id: data.id, truth: caseTruthFromStored(data.truth ?? {}) };
  }

  async loadState(encounterId: string): Promise<PatientState | null> {
    // select * so this works before AND after the `version` column exists.
    const { data, error } = await this.db.from("simulator_patient_state").select("*").eq("encounter_id", encounterId).maybeSingle();
    if (error) throw new Error(`loadState failed: ${error.message}`);
    if (data && typeof data.version === "number") this.versions.set(encounterId, data.version);
    const s = data?.state;
    return s && Object.keys(s).length ? (s as PatientState) : null;
  }

  /** Compare-and-swap save: rejects (StateConflictError) if another request saved
   *  since we loaded, so two concurrent turns can't silently overwrite each other. */
  async saveState(state: PatientState): Promise<void> {
    const expected = this.versions.get(state.encounterId);
    if (expected !== undefined) {
      const { data, error } = await this.db.rpc("sim_save_state",
        { p_encounter: state.encounterId, p_state: state, p_expected_version: expected });
      if (!error) {
        if (data === null || data === undefined) throw new StateConflictError(state.encounterId);
        this.versions.set(state.encounterId, Number(data));
        return;
      }
      if (!missingFn(error)) throw new Error(`saveState failed: ${error.message}`);
      // Migration not applied yet → legacy last-write-wins upsert (today's behaviour).
    }
    const { error } = await this.db.from("simulator_patient_state").upsert(
      { encounter_id: state.encounterId, state, updated_at: new Date().toISOString() },
      { onConflict: "encounter_id" },
    );
    if (error) throw new Error(`saveState failed: ${error.message}`);
  }

  async appendEvents(encounterId: string, events: SimEvent[]): Promise<void> {
    if (!events.length) return;
    const rows = events.map((e) => ({
      encounter_id: encounterId,
      event_type: e.type,
      score_delta: e.scoreDelta ?? 0,
      payload: e,
    }));
    const { error } = await this.db.from("simulator_encounter_events").insert(rows);
    if (error) throw new Error(`appendEvents failed: ${error.message}`);
  }

  async recordModelCall(encounterId: string, log: Record<string, unknown>): Promise<void> {
    await this.recordModelCalls(encounterId, [log]);
  }

  /** Telemetry: one batched insert; tagged with the request id. Never throws. */
  async recordModelCalls(encounterId: string, logs: Record<string, unknown>[]): Promise<void> {
    if (!logs.length) return;
    const rows = logs.map((log) => ({
      encounter_id: encounterId,
      log: this.ctx.requestId ? { ...log, requestId: this.ctx.requestId } : log,
    }));
    const { error } = await this.db.from("simulator_model_calls").insert(rows);
    if (error) logEvent("error", "sim_model_calls_write_failed", { encounter_id: encounterId, n: rows.length, msg: error.message });
  }

  /** Mark the encounter completed so server-side gating can tell a finished case
   *  from an abandoned one (drives the one-free-case-per-non-Pro-user limit). */
  async markCompleted(encounterId: string): Promise<void> {
    const { error } = await this.db.from("simulator_encounters")
      .update({ status: "completed", ended_at: new Date().toISOString(), phase: "debrief" })
      .eq("id", encounterId);
    if (error) throw new Error(`markCompleted failed: ${error.message}`);
  }

  /** Persist a finished encounter's performance — at most once per encounter.
   *  `user_id` is filled server-side by a trigger from the encounter. */
  async savePerformance(record: Record<string, unknown>): Promise<void> {
    const row = {
      encounter_id: record.encounterId,
      case_id: record.caseId,
      overall_score: record.overallScore,
      category_scores: record.categoryScores,
      detail: {
        criticalErrors: record.criticalErrors,
        cognitiveBiases: record.cognitiveBiases,
        recommendedLearningAreas: record.recommendedLearningAreas,
      },
    };
    let { error } = await this.db.from("simulator_performance")
      .upsert(row, { onConflict: "encounter_id", ignoreDuplicates: true });
    if (error && error.code === "42P10") {
      // No unique index yet (migration pending) → plain insert, as before.
      ({ error } = await this.db.from("simulator_performance").insert(row));
    }
    if (error) logEvent("error", "sim_performance_write_failed", { encounter_id: record.encounterId, msg: error.message });
  }
}

// ---- Case bootstrap (intro + truth + rubric → initial Patient State) -------

export interface CaseBundle {
  truth: CaseTruth;
  rubric: CaseRubric;
  intro: Record<string, unknown>;
  /** Free-text ground-truth narrative — drives the Investigation Result Engine. */
  scenario?: string;
  /** Clinical guideline text the case is built on. */
  guidelines?: string;
}

/** Load a case and adapt it to the engine's CaseTruth + scoring CaseRubric. */
export async function loadCaseBundle(db: SupabaseClient, caseId: string): Promise<CaseBundle | null> {
  const { data } = await db.from("simulator_cases")
    .select("intro, truth, rubric, scenario, guidelines").eq("id", caseId).maybeSingle();
  if (!data) return null;
  const truth = caseTruthFromStored((data.truth ?? {}) as Record<string, unknown>);
  const rubric = caseRubricFromStored((data.rubric ?? {}) as Record<string, unknown>, truth.correctDiagnosis);
  return {
    truth, rubric, intro: (data.intro ?? {}) as Record<string, unknown>,
    scenario: typeof data.scenario === "string" ? data.scenario : undefined,
    guidelines: typeof data.guidelines === "string" ? data.guidelines : undefined,
  };
}

/** The clinical "scenario" the Investigation Result Engine reasons from, built
 *  from the case the admin already authored (the pasted JSON → intro + truth):
 *  patient, complaint, history, exam, baseline vitals, and any authored
 *  investigation results (so an unauthored test stays consistent with them). A
 *  case MAY override this with an explicit `scenario` field, but none is required.
 *  The correct diagnosis is passed to the engine separately and never appears
 *  here — the engine must never name it. */
export function caseScenarioText(bundle: CaseBundle): string {
  if (bundle.scenario && bundle.scenario.trim()) return bundle.scenario.trim();
  const t = bundle.truth;
  const intro = bundle.intro;
  const lines: string[] = [];
  const patient = (intro.patient as Record<string, unknown>) ?? {};
  const name = typeof patient.name === "string" ? patient.name : "Patient";
  const age = patient.age ?? "?";
  const sex = typeof patient.sex === "string" ? patient.sex : "";
  lines.push(`PATIENT: ${name}, ${age}y ${sex}`.trim());
  if (typeof intro.chief_complaint === "string" && intro.chief_complaint) {
    lines.push(`PRESENTING COMPLAINT: ${intro.chief_complaint}`);
  }
  const hx = Object.entries(t.history);
  if (hx.length) {
    lines.push("HISTORY:");
    for (const [k, v] of hx) lines.push(`- ${k.replace(/_/g, " ")}: ${v}`);
  }
  const exam = Object.entries(t.examBySystem);
  if (exam.length) {
    lines.push("EXAMINATION FINDINGS:");
    for (const [sys, fs] of exam) lines.push(`- ${sys}: ${fs.map((f) => f.finding).join("; ")}`);
  }
  const b = t.physiology?.baseline;
  if (b) {
    const vit = [
      b.hr != null ? `HR ${b.hr}` : null,
      b.sbp != null && b.dbp != null ? `BP ${b.sbp}/${b.dbp}` : null,
      b.rr != null ? `RR ${b.rr}` : null,
      b.spo2 != null ? `SpO2 ${b.spo2}%` : null,
      b.tempC != null ? `Temp ${b.tempC}°C` : null,
    ].filter(Boolean).join(", ");
    if (vit) lines.push(`BASELINE VITALS: ${vit}`);
  }
  const inv = Object.entries(t.investigations);
  if (inv.length) {
    lines.push("ESTABLISHED INVESTIGATION RESULTS (authored for this case — keep any new result consistent with these):");
    for (const [key, r] of inv) {
      const val = typeof r.result === "string" ? r.result : JSON.stringify(r.result);
      lines.push(`- ${r.name || key}: ${val}`);
    }
  }
  return lines.join("\n");
}

/** Guideline context for the engine: the explicit `guidelines` field if a case
 *  has one, else a reference to the guideline link(s) already on the case
 *  (intro.guidelines). The case's clinical facts are already baked into `truth`
 *  (it was authored from the guideline), so this is a pointer, not the whole text. */
export function caseGuidelinesText(bundle: CaseBundle): string {
  if (bundle.guidelines && bundle.guidelines.trim()) return bundle.guidelines.trim();
  const g = bundle.intro.guidelines;
  const links = Array.isArray(g) ? g.filter((x): x is string => typeof x === "string")
    : (typeof g === "string" ? [g] : []);
  return links.length ? `Reference guideline(s): ${links.join(", ")}` : "";
}

/** Build the initial central Patient State for a new encounter from the case. */
export function bootstrapPatientState(encounterId: string, caseId: string, intro: Record<string, unknown>, truth: CaseTruth): PatientState {
  const p = (intro.patient as Record<string, unknown>) ?? {};
  const persona = (intro.personality as Record<string, unknown>) ?? {};
  const asStr = (v: unknown) => (typeof v === "string" ? v : undefined);
  return createPatientState({
    encounterId,
    caseId,
    demographics: {
      name: asStr(p.name) ?? "Patient",
      age: typeof p.age === "number" ? p.age : Number(p.age ?? 0) || 0,
      sex: (asStr(p.sex) as Sex) ?? "unknown",
      occupation: asStr(p.occupation),
    },
    persona: {
      personality: asStr(persona.personality),
      anxiety: persona.anxiety as PatientState["persona"]["anxiety"],
      cooperation: persona.cooperation as PatientState["persona"]["cooperation"],
      talkativeness: persona.talkativeness as PatientState["persona"]["talkativeness"],
      healthLiteracy: persona.health_literacy as PatientState["persona"]["healthLiteracy"],
      language: asStr(persona.language),
    },
    presentingComplaint: asStr(intro.chief_complaint) ?? "",
    // Starts worsening: an untreated/mismanaged patient deteriorates over time.
    // Correct treatment flips this to "improving" (see Orchestrator.treat).
    disease: { id: caseId, name: truth.correctDiagnosis || "Undifferentiated", severity: "moderate", stage: "", trajectory: "worsening" },
    vitals: truth.physiology.baseline,
    hidden: { correctDiagnosis: truth.correctDiagnosis, occultFindings: [], latentResults: [], redFlags: [] },
  });
}

// ---- Tolerant adapter: existing simulator_cases.truth → CaseTruth ----------
//
// So the engine runs on already-authored cases (e.g. seeded SIM_001) without
// re-authoring. Later prompts can store CaseTruth natively.

export function caseTruthFromStored(raw: Record<string, unknown>): CaseTruth {
  const history: Record<string, string> = {};
  const h = (raw.history as Record<string, unknown>) ?? {};
  for (const [k, v] of Object.entries(h)) if (typeof v === "string") history[k] = v;
  for (const k of ["associated_symptoms", "past_medical_history", "medications", "allergies", "family_history"]) {
    if (typeof raw[k] === "string") history[k] = raw[k] as string;
  }
  const social = raw.social_history as Record<string, unknown> | undefined;
  if (social) for (const [k, v] of Object.entries(social)) if (typeof v === "string") history[`social_${k}`] = v;

  const examBySystem: Record<string, ExamFinding[]> = {};
  const pe = (raw.physical_exam as Record<string, unknown>) ?? {};
  for (const [system, finding] of Object.entries(pe)) {
    if (typeof finding === "string") examBySystem[system] = [{ system, finding, abnormal: undefined }];
  }

  const investigations: Record<string, InvestigationResult> = {};
  const inv = (raw.investigations as Record<string, unknown>) ?? {};
  const images = resultImages(raw);
  for (const [key, result] of Object.entries(inv)) {
    investigations[key] = { key, name: key, result: typeof result === "string" ? result : JSON.stringify(result) };
    // An ECG is written out, never pictured, so it says itself whether it is abnormal.
    if (ECG_KEY.test(key)) {
      investigations[key].category = "ecg";
      investigations[key].abnormal = ecgIsAbnormal(raw, String(result));
      continue;
    }
    const image = images.get(key.trim().toLowerCase());
    if (image) { investigations[key].imageUrl = image.url; investigations[key].imageType = image.type; }
  }

  const baseline = parseVitals((raw.vital_signs as Record<string, unknown>) ?? {});
  // Generalised bedside scores (GCS, APGAR, pain, BMI …) the case states. GCS /
  // pain / BMI also seed the live vitals so the physiology engine can move them.
  const clinicalScores = extractClinicalScores(raw);
  const scoreNum = (name: string) => {
    const s = clinicalScores.find((c) => c.name === name);
    const n = s ? Number(s.value) : NaN;
    return Number.isFinite(n) ? n : undefined;
  };
  baseline.gcs ??= scoreNum("GCS");
  baseline.painScore ??= scoreNum("Pain score");
  baseline.bmi ??= scoreNum("BMI");

  // Physiology targets: where vitals head when the patient WORSENS (untreated /
  // mismanaged) vs RECOVERS (treated correctly). A case may state them explicitly
  // under `physiology`; otherwise we derive sensible ones from the baseline so
  // every case is dynamic (only already-abnormal vitals deteriorate).
  const phys = (raw.physiology as Record<string, unknown>) ?? {};
  const deteriorated = phys.deteriorated
    ? parseVitals(phys.deteriorated as Record<string, unknown>)
    : deriveDeteriorated(baseline);
  const recovered = phys.recovered
    ? parseVitals(phys.recovered as Record<string, unknown>)
    : deriveRecovered(baseline);
  const minutesToCritical = typeof phys.minutesToCritical === "number" ? phys.minutesToCritical : 30;

  return {
    history,
    examBySystem,
    investigations,
    physiology: { baseline, deteriorated, recovered, minutesToCritical },
    pharmacology: { rules: [] },
    correctDiagnosis: typeof raw.diagnosis === "string" ? raw.diagnosis : "",
    clinicalScores,
    ecg: extractEcgPattern(raw),
  };
}

// Normal adult reference vitals (used only to decide which way is "abnormal").
const NORMAL = { hr: 80, sbp: 118, dbp: 76, rr: 16, spo2: 98, tempC: 37.0, gcs: 15, painScore: 0 };

/** Push each already-abnormal vital further in its dangerous direction. Vitals
 *  that are near normal are left alone (benign cases barely deteriorate). */
function deriveDeteriorated(b: VitalSigns): VitalSigns {
  const worse = (v: number | undefined, n: number, amt: number, thresh: number): number | undefined => {
    if (v === undefined) return undefined;
    const dev = v - n;
    if (Math.abs(dev) < thresh) return v;
    return dev > 0 ? v + amt : v - amt;
  };
  return {
    ...b,
    hr: worse(b.hr, NORMAL.hr, 35, 12),
    sbp: worse(b.sbp, NORMAL.sbp, 25, 12),
    dbp: worse(b.dbp, NORMAL.dbp, 15, 10),
    rr: worse(b.rr, NORMAL.rr, 12, 4),
    spo2: b.spo2 === undefined ? undefined : (b.spo2 < 96 ? Math.max(55, b.spo2 - 10) : b.spo2),
    tempC: b.tempC === undefined ? undefined
      : (Math.abs(b.tempC - NORMAL.tempC) < 0.6 ? b.tempC : (b.tempC > NORMAL.tempC ? b.tempC + 1.2 : b.tempC - 1.2)),
    gcs: b.gcs === undefined ? undefined : (b.gcs < 15 ? Math.max(3, b.gcs - 4) : b.gcs),
    capturedAtMin: 0,
  };
}

/** Move each vital most of the way toward normal (a clear, plausible recovery). */
function deriveRecovered(b: VitalSigns): VitalSigns {
  const toward = (v: number | undefined, n: number, dec = 0): number | undefined => {
    if (v === undefined) return n;
    const p = Math.pow(10, dec);
    return Math.round((v + (n - v) * 0.85) * p) / p;
  };
  return {
    ...b,
    hr: toward(b.hr, NORMAL.hr),
    sbp: toward(b.sbp, NORMAL.sbp),
    dbp: toward(b.dbp, NORMAL.dbp),
    rr: toward(b.rr, NORMAL.rr),
    spo2: b.spo2 === undefined ? 98 : Math.max(b.spo2, 97),
    tempC: toward(b.tempC, NORMAL.tempC, 1),
    gcs: 15,
    painScore: 0,
    capturedAtMin: 0,
  };
}

/** Parse authored vitals strings ("104 bpm", "148/92 mmHg", "96% RA") to numbers. */
export function parseVitals(v: Record<string, unknown>): VitalSigns {
  const num = (s: unknown): number | undefined => {
    if (typeof s === "number") return s;
    if (typeof s !== "string") return undefined;
    const m = s.match(/-?\d+(\.\d+)?/);
    return m ? Number(m[0]) : undefined;
  };
  const bp = typeof v.BP === "string" ? v.BP.match(/(\d+)\s*\/\s*(\d+)/) : null;
  return {
    hr: num(v.HR),
    sbp: bp ? Number(bp[1]) : undefined,
    dbp: bp ? Number(bp[2]) : undefined,
    rr: num(v.RR),
    spo2: num(v.SpO2),
    tempC: num(v.Temp),
    capturedAtMin: 0,
  };
}
