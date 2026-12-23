// =============================================================================
// Cortex Simulation Engine — Core Engine
//
// The orchestrator for ONE encounter. It owns the Patient State, drives the sim
// clock, resolves student actions through the DETERMINISTIC systems (never an
// LLM for clinical facts), routes reasoning/teaching tasks through the Model
// Router, appends every action to the event log, and enforces the invariant that
// a model can NEVER contradict the Patient State.
//
// Individual agents (conversation, reasoning, bias, tutor, evaluator) are NOT
// implemented here — they are built on top of this engine in later prompts. The
// engine gives them: read access to a safe state view, a guarded model-call
// path, and a whitelist of soft state proposals they may commit.
// =============================================================================

import {
  type PatientState, type SafePatientView, type ExamFinding, type ExamTechnique,
  type InvestigationResult, type Medication, type Likelihood, type EncounterStatus,
  type Demographics, type PatientPersona, type Symptom, type Allergy, type DiseaseModel,
  toSafeView, clonePatientState,
} from "./patient_state.ts";
import { type SimEvent, type NewEvent, appendEvent } from "./events.ts";
import { type CaseTruth, type DeterministicSystems, type PharmOutcome } from "./deterministic.ts";
import { imageTypeFor, matchPictured } from "./picture_match.ts";
import { type MedicationOrder, type MedicationEvaluation } from "./pharmacology.ts";
import { type ModelRouter, type ModelRole, type ModelRequest, type ModelResponse } from "./model_router.ts";
import { type InvestigationInference, type InvestigationInferenceInput } from "./investigation_engine.ts";

/** The only state changes a MODEL is ever allowed to make. Deterministic clinical
 *  facts (vitals, findings, results, confirmed diagnosis, disease) are engine-only,
 *  so no LLM output can overwrite or contradict them. */
export type ModelProposal =
  | { kind: "add_differential"; name: string; likelihood?: Likelihood }
  | { kind: "note"; text: string };

export interface EngineDeps {
  state: PatientState;
  truth: CaseTruth;
  systems: DeterministicSystems;
  router: ModelRouter;
  /** Optional LLM resolver for investigations the case did NOT author. When set,
   *  an unauthored test is inferred from the case scenario + guidelines by the
   *  Investigation Result Engine; authored results always win over it. */
  investigationInference?: InvestigationInference;
}

export class SimulationEngine {
  private state: PatientState;
  private readonly pending: SimEvent[] = []; // events not yet flushed to the store

  constructor(private readonly deps: EngineDeps) {
    this.state = deps.state;
  }

  // ---- Reads ---------------------------------------------------------------

  /** Full state — engine/agents on the server may read it; never sent to clients. */
  getState(): Readonly<PatientState> { return this.state; }
  /** Safe view for conversation models: excludes hidden truth + raw event log. */
  getSafeView(): SafePatientView { return toSafeView(this.state); }

  /** The case's ground truth. ONLY server-side evaluator/teacher agents (tutor,
   *  evaluator) read this to judge and teach — it is never exposed to the client
   *  or the conversation model. */
  getCaseTruth(): Readonly<CaseTruth> { return this.deps.truth; }

  /** The facts the PATIENT could disclose — the Patient Agent's only knowledge
   *  base. Assembled from the case's honest history answers + the patient's own
   *  symptoms/meds/allergies + a lay-terms subjective status. Deliberately never
   *  includes exam findings, investigation results, the diagnosis or `hidden`
   *  truth, so the Patient Agent cannot reveal or invent those. */
  getPatientKnowledge(): PatientKnowledge {
    return {
      demographics: this.state.demographics,
      persona: this.state.persona,
      presentingComplaint: this.state.presentingComplaint,
      answerable: this.deps.truth.history,
      symptoms: this.state.symptoms,
      medications: this.state.medications,
      allergies: this.state.allergies,
      subjectiveStatus: subjectiveFromDisease(this.state.disease),
    };
  }
  /** Events appended during this engine session (to persist). */
  drainPendingEvents(): SimEvent[] { return this.pending.splice(0, this.pending.length); }
  allEvents(): readonly SimEvent[] { return this.state.eventHistory; }

  // ---- Sim clock + physiology (deterministic) ------------------------------

  /** Set the disease trajectory (improving / stable / worsening). Drives which
   *  way vitals drift on the next physiology tick. */
  setTrajectory(t: "improving" | "stable" | "worsening"): void {
    this.state.disease.trajectory = t;
  }

  advanceTime(minutes: number): void {
    if (minutes <= 0) return;
    const before = this.state.timeElapsedMin;
    const step = this.deps.systems.physiologyStep(this.state, this.deps.truth, minutes);
    this.state.timeElapsedMin += minutes;
    this.state.vitals = step.vitals;
    this.state.vitalsHistory.push(step.vitals);
    // Deterministic deterioration/recovery may have raised severity or fired complications.
    this.state.disease.severity = step.severity;
    for (const c of step.complicationsTriggered) {
      if (!this.state.complications.includes(c.id)) this.state.complications.push(c.id);
      this.log({ atMin: this.state.timeElapsedMin, actor: "engine", type: "engine.error.detected",
                 data: { complication: c.id, name: c.name, note: c.note }, scoreDelta: 0 });
    }
    this.log({ atMin: this.state.timeElapsedMin, actor: "engine", type: "engine.physiology.tick",
               data: { minutes, vitals: step.vitals, severity: step.severity, complications: step.complicationsTriggered.map((c) => c.id) } });
    // Deliver any investigation results whose turnaround has now elapsed.
    for (const r of this.state.investigationResults) {
      if (r.resultedAtMin !== undefined && r.resultedAtMin > before && r.resultedAtMin <= this.state.timeElapsedMin) {
        this.log({ atMin: this.state.timeElapsedMin, actor: "engine", type: "engine.investigation.result",
                   data: { key: r.key, result: r, delivered: true } });
      }
    }
    this.touch();
  }

  // ---- Deterministic student actions (no LLM) ------------------------------

  /** Examine one system (optionally one technique). Returns ONLY the case's
   *  predefined findings for what was performed — never anything else. */
  performExamination(system: string, technique?: ExamTechnique, maneuver?: string): ExamFinding[] {
    const at = this.state.timeElapsedMin;
    this.state.student.examinations.push({ atMin: at, system, maneuver: maneuver ?? technique });
    this.log({ atMin: at, actor: "student", type: "student.examination", data: { system, technique, maneuver } });

    const findings = this.deps.systems.resolveExam(this.state, this.deps.truth, system, technique, maneuver)
      .map((f) => ({ ...f, revealedAtMin: at }));
    for (const f of findings) {
      if (!this.state.examFindings.some((e) => e.system === f.system && e.finding === f.finding)) {
        this.state.examFindings.push(f);
      }
    }
    this.touch();
    this.log({ atMin: at, actor: "engine", type: "engine.exam.result", data: { system, technique, maneuver, findings } });
    return findings;
  }

  /** Order an investigation. Validates + checks availability, applies the
   *  predefined turnaround (result becomes available only once the sim clock
   *  passes it — see advanceTime), stores it in state, and records the action. */
  /** In-flight LLM inferences started by prefetchInvestigations, by normalised key. */
  private readonly prefetched = new Map<string, Promise<InvestigationResult | null>>();

  /** Tests ordered together as one batch are independent of each other: start the
   *  LLM inference for every un-authored one IN PARALLEL, each from the chart as it
   *  stood when the batch was ordered. orderInvestigation() then applies them one by
   *  one, in order, exactly as before (same logging, timing, scoring). Authored
   *  results are deterministic and are never prefetched. */
  prefetchInvestigations(keys: string[]): void {
    const infer = this.deps.investigationInference;
    if (!infer) return;
    for (const key of keys) {
      const norm = key.trim().toLowerCase();
      const authored = !!(this.deps.truth.investigations[this.caseTestFor(key)] ?? this.deps.truth.investigations[norm]);
      if (authored || this.prefetched.has(norm)
          || this.state.investigationResults.some((r) => r.key === norm || r.key === key)) continue;
      this.prefetched.set(norm, infer(this.buildInvestigationInput(key)).catch(() => null));
    }
  }

  async orderInvestigation(key: string): Promise<InvestigationOrderOutcome> {
    const at = this.state.timeElapsedMin;
    this.state.student.investigations.push({ atMin: at, key });
    this.log({ atMin: at, actor: "student", type: "student.investigation.order", data: { key } });

    // Authored results always win. If the case didn't author this test and an
    // Investigation Result Engine is wired, infer it from the scenario+guidelines;
    // otherwise fall back to the deterministic catalog ("unremarkable"/unavailable).
    // A test the case has a picture of is the case's own test, whatever the catalogue calls it.
    const test = this.caseTestFor(key);
    const norm = test.trim().toLowerCase();
    const authored = !!(this.deps.truth.investigations[test] ?? this.deps.truth.investigations[norm]);
    let result = authored
      ? this.deps.systems.resolveInvestigation(this.state, this.deps.truth, test).result
      : undefined;

    if (!result && !authored && this.deps.investigationInference) {
      // A batch order (prefetchInvestigations) may already have this inference in flight.
      const pre = this.prefetched.get(norm);
      if (pre) this.prefetched.delete(norm);
      const inferred = await (pre ?? this.deps.investigationInference(this.buildInvestigationInput(key)));
      if (inferred) result = inferred;
    }

    if (!result) {
      const lookup = this.deps.systems.resolveInvestigation(this.state, this.deps.truth, test);
      if (!lookup.available || !lookup.result) {
        this.log({ atMin: at, actor: "engine", type: "system.note", data: { key, unavailable: true, reason: lookup.reason } });
        return { available: false, pending: false, reason: lookup.reason };
      }
      result = lookup.result;
    }
    const lookup = { available: true as const, result };

    // Results are returned immediately — there is no "let time pass" step in the
    // UI, so every investigation resolves the moment it's ordered.
    const turnaround = 0;
    const resultedAtMin = at + turnaround;
    const stored: InvestigationResult = { ...lookup.result, orderedAtMin: at, resultedAtMin };
    // Abnormal IMAGING should always carry an illustrative image — authored results
    // often don't set the flag (only the LLM-inferred path does), so derive it here.
    // Never for ECG / labs / urine / micro (an image model can't draw a valid tracing).
    ensureImagingImageFlag(stored);
    if (!this.state.investigationResults.some((r) => r.key === stored.key)) {
      this.state.investigationResults.push(stored);
    }
    this.touch();

    if (turnaround <= 0) {
      this.log({ atMin: at, actor: "engine", type: "engine.investigation.result", data: { key: stored.key, result: stored, delivered: true } });
      return { available: true, pending: false, result: stored, readyAtMin: resultedAtMin };
    }
    this.log({ atMin: at, actor: "engine", type: "system.note", data: { key: stored.key, orderedPending: true, readyAtMin: resultedAtMin } });
    return { available: true, pending: true, result: stored, readyAtMin: resultedAtMin };
  }

  /** The case's own name for an ordered ECG (it must agree with the live monitor) or a test it
   *  has a picture of; otherwise the order as typed. */
  private caseTestFor(key: string): string {
    const all = this.deps.truth.investigations;
    if (all[key] ?? all[key.trim().toLowerCase()]) return key;
    return matchPictured(key, Object.keys(all).filter((k) =>
      all[k].imageUrl || (imageTypeFor(k) === "ecg" && !/^\s*(not |un)(indicated|performed|done|necessary)/i.test(String(all[k].result))))) ?? key;
  }

  /** Assemble the context the Investigation Result Engine needs: patient snapshot,
   *  the (never-revealed) correct diagnosis for consistency, and everything already
   *  gathered this encounter so a new result can't contradict the picture. */
  private buildInvestigationInput(key: string): InvestigationInferenceInput {
    const s = this.state;
    return {
      key: key.trim().toLowerCase(),
      requestedName: key,
      patient: {
        name: s.demographics.name,
        age: s.demographics.age,
        sex: s.demographics.sex,
        complaint: s.presentingComplaint,
        vitals: s.vitals,
      },
      correctDiagnosis: this.deps.truth.correctDiagnosis,
      previousInvestigations: s.investigationResults.map((r) => ({
        name: r.name,
        result: typeof r.result === "string" ? r.result : JSON.stringify(r.result),
        abnormal: r.abnormal,
      })),
      examFindings: s.examFindings.map((f) => ({ system: f.system, finding: f.finding, abnormal: f.abnormal })),
    };
  }

  /** Investigation results whose turnaround has elapsed (i.e. visible to the
   *  student now). Pending results are withheld until the clock catches up. */
  availableInvestigationResults(): InvestigationResult[] {
    return this.state.investigationResults.filter(
      (r) => (r.resultedAtMin ?? 0) <= this.state.timeElapsedMin);
  }

  /** Give a medication from a structured order — the full pharmacology pipeline.
   *  Steps 1–6 (validate / dose / route / allergy / contraindication / interaction
   *  / effect) run deterministically in the Pharmacology Engine; the engine then
   *  performs steps 7–8: update Patient State and record the event. The LLM is
   *  never involved in deciding the effect. */
  administerMedication(order: MedicationOrder): MedicationEvaluation {
    const at = this.state.timeElapsedMin;
    const evalResult = this.deps.systems.evaluateMedication(this.state, this.deps.truth, order);
    const label = evalResult.spec?.generic ?? order.rawDrug;

    if (!evalResult.recognised) {
      // Still record it in the chart as an administered treatment so the student
      // sees everything they gave — it just carries no simulated clinical effect
      // and doesn't feed the pharmacology scoring (it's not in the formulary).
      this.state.medications.push({
        name: order.rawDrug,
        dose: order.doseValue !== undefined ? `${order.doseValue}${order.doseUnit ?? ""}` : undefined,
        route: order.route, startedAtMin: at,
      });
      this.log({ atMin: at, actor: "student", type: "student.treatment", data: { order, recognised: false } });
      this.touch();
      return evalResult;
    }

    // Wrong route → not given: nothing enters the chart and nothing changes;
    // the reply tells the student which routes are valid.
    if (evalResult.notGiven) {
      this.log({ atMin: at, actor: "student", type: "student.treatment",
                 data: { order, drug: label, route: order.route, notGiven: true } });
      this.touch();
      return evalResult;
    }

    // 7) Update Patient State.
    this.state.medications.push({
      name: evalResult.spec!.generic, drugClass: evalResult.spec!.drugClass,
      dose: order.doseValue !== undefined ? `${order.doseValue}${order.doseUnit ?? ""}` : undefined,
      route: order.route, startedAtMin: at,
    });
    const beneficial = !evalResult.harmful && evalResult.safe &&
      (evalResult.effect.kind === "curative" || evalResult.effect.kind === "supportive" || evalResult.effect.kind === "symptomatic");
    this.state.student.decisions.push({ atMin: at, kind: "treatment", value: label, correct: beneficial });

    // 8) Record the event(s).
    this.log({ atMin: at, actor: "student", type: "student.treatment",
               data: { order, drug: label, dose: order.doseValue, route: order.route } });

    if (evalResult.harmful || !evalResult.safe) {
      const detail = evalResult.allergyConflicts.length ? `Allergy: ${label} (${evalResult.allergyConflicts.join(", ")})`
        : evalResult.contraindications.length ? `Contraindicated: ${label} (${evalResult.contraindications.join(", ")})`
        : `Harmful: ${label}`;
      this.state.student.errors.push({ atMin: at, category: "safety", detail, harmful: true });
      this.log({ atMin: at, actor: "engine", type: "engine.error.detected", data: { drug: label, evaluation: evalResult }, scoreDelta: -1 });
    } else {
      // A beneficial drug shifts the deterministic trajectory + nudges vitals on the next tick.
      if (evalResult.effect.trajectory) this.state.disease.trajectory = evalResult.effect.trajectory;
      if (evalResult.effect.resolvesComplication) {
        this.state.complications = this.state.complications.filter((id) => id !== evalResult.effect.resolvesComplication);
      }
      this.log({ atMin: at, actor: "engine", type: "engine.pharmacology.effect",
                 data: { drug: label, effect: evalResult.effect, doseAssessment: evalResult.doseAssessment, interactions: evalResult.interactions } });
    }
    this.touch();
    return evalResult;
  }

  /** Backward-compatible wrapper: give a structured Medication and get the simple
   *  PharmOutcome. New callers should prefer `administerMedication(order)`. */
  prescribeMedication(med: Medication): PharmOutcome {
    const outcome = this.deps.systems.pharmacology(this.state, this.deps.truth, med);
    this.administerMedication({
      rawDrug: med.name, drugId: med.name,
      doseValue: undefined, route: med.route as MedicationOrder["route"], freeText: med.name,
    });
    return outcome;
  }

  recordDifferential(name: string, likelihood?: Likelihood, source: "student" | "model" = "student"): void {
    if (!this.state.differentials.some((d) => d.name.toLowerCase() === name.toLowerCase())) {
      this.state.differentials.push({ name, likelihood, source });
    }
    if (source === "student") {
      const at = this.state.timeElapsedMin;
      this.state.student.decisions.push({ atMin: at, kind: "differential", value: name });
      this.log({ atMin: at, actor: "student", type: "student.differential", data: { name, likelihood } });
    }
    this.touch();
  }

  /** Deterministic correctness check against ground truth. */
  submitDiagnosis(name: string): { correct: boolean } {
    const at = this.state.timeElapsedMin;
    const correct = name.trim().toLowerCase() === this.deps.truth.correctDiagnosis.trim().toLowerCase();
    this.state.confirmedDiagnosis = name;
    this.state.student.decisions.push({ atMin: at, kind: "diagnosis", value: name, correct });
    if (!correct) {
      this.state.student.errors.push({ atMin: at, category: "commission", detail: `Incorrect diagnosis: ${name}` });
    }
    this.log({ atMin: at, actor: "student", type: "student.diagnosis", data: { name, correct }, scoreDelta: correct ? 0 : -1 });
    this.touch();
    return { correct };
  }

  /** Record a referral to one or more specialty teams, with an optional referral
   *  note. Each named specialty is also logged as a decision so the evaluator sees
   *  it when scoring the management plan / disposition. */
  recordReferral(specialties: string[], note?: string): void {
    const clean = (specialties ?? []).map((s) => s.trim()).filter(Boolean);
    if (!clean.length) return;
    const at = this.state.timeElapsedMin;
    const trimmedNote = (note ?? "").trim();
    if (!Array.isArray(this.state.referrals)) this.state.referrals = [];
    this.state.referrals.push({ atMin: at, specialties: clean, note: trimmedNote || undefined });
    for (const sp of clean) {
      this.state.student.decisions.push({ atMin: at, kind: "referral", value: sp });
    }
    this.log({ atMin: at, actor: "student", type: "student.referral", data: { specialties: clean, note: trimmedNote } });
    this.touch();
  }

  /** Record a transfer of a critical patient to a higher-care unit — the terminal
   *  disposition that substitutes for discharge. Stores the destination + ISBAR
   *  handover so the evaluator can score the unit choice and the handover quality. */
  recordTransfer(destination: string, handover: string): void {
    const dest = (destination ?? "").trim();
    const note = (handover ?? "").trim();
    if (!dest) return;
    const at = this.state.timeElapsedMin;
    this.state.transfer = { atMin: at, destination: dest, handover: note };
    this.state.student.decisions.push({ atMin: at, kind: "disposition", value: `Transfer → ${dest}` });
    this.log({ atMin: at, actor: "student", type: "student.transfer", data: { destination: dest, handover: note } });
    this.touch();
  }

  /** Record an escalation decision (senior review / admission / code). */
  recordEscalation(value: string): void {
    const at = this.state.timeElapsedMin;
    this.state.student.decisions.push({ atMin: at, kind: "escalation", value });
    this.log({ atMin: at, actor: "student", type: "student.escalation", data: { value } });
    this.touch();
  }

  recordQuestion(text: string, intent?: string): void {
    const at = this.state.timeElapsedMin;
    this.state.student.questions.push({ atMin: at, text, intent });
    this.log({ atMin: at, actor: "student", type: "student.question", data: { text, intent } });
    this.touch();
  }

  /** Log the patient's spoken reply so the conversation can be reconstructed from
   *  the persisted event history (the Patient Agent is stateless per turn). */
  recordPatientUtterance(text: string, emotion?: string): void {
    this.log({ atMin: this.state.timeElapsedMin, actor: "patient", type: "patient.utterance", data: { text, emotion } });
  }

  /** Record that the student successfully elicited a history domain (from the
   *  Patient Agent's disclosed keys). This makes history scoring exact rather
   *  than keyword-heuristic. Facts default to the case's honest answer. */
  recordHistoryElicited(domain: string, text?: string): void {
    if (!this.state.history.some((h) => h.domain === domain)) {
      this.state.history.push({ domain, text: text ?? this.deps.truth.history[domain] ?? "" });
      this.touch();
    }
  }

  transitionTo(status: EncounterStatus): void {
    const from = this.state.meta.status;
    this.state.meta.status = status;
    this.log({ atMin: this.state.timeElapsedMin, actor: "engine", type: "engine.state.transition", data: { from, to: status } });
    this.touch();
  }

  // ---- Model access for agents (guarded) -----------------------------------

  /** Route a reasoning/teaching task through the Model Router. Logs request +
   *  response as events. Agents (later prompts) build the request; the engine
   *  only provides routing, logging and the safe state view via `getSafeView()`. */
  async invokeModel(role: ModelRole, req: ModelRequest): Promise<ModelResponse> {
    const at = this.state.timeElapsedMin;
    const spec = this.deps.router.spec(role);
    this.log({ atMin: at, actor: "model", type: "model.request", data: { role, spec } });
    const res = await this.deps.router.run(role, req);
    this.log({ atMin: at, actor: "model", type: "model.response", data: { role, usage: res.usage } });
    return res;
  }

  /** Streaming variant of invokeModel — deltas via `onDelta`, full result returned.
   *  Same routing/logging; used by the low-latency voice path. */
  async invokeModelStream(role: ModelRole, req: ModelRequest, onDelta: (t: string) => void): Promise<ModelResponse> {
    const at = this.state.timeElapsedMin;
    const spec = this.deps.router.spec(role);
    this.log({ atMin: at, actor: "model", type: "model.request", data: { role, spec, streaming: true } });
    const res = await this.deps.router.runStreaming(role, req, onDelta);
    this.log({ atMin: at, actor: "model", type: "model.response", data: { role, usage: res.usage } });
    return res;
  }

  /** Commit a model-proposed change ONLY if it's on the soft-change whitelist.
   *  Anything that would touch a deterministic clinical fact is impossible by
   *  construction, so a model can never contradict the Patient State. Returns
   *  whether the proposal was accepted. */
  applyProposal(proposal: ModelProposal): boolean {
    const at = this.state.timeElapsedMin;
    switch (proposal.kind) {
      case "add_differential":
        this.recordDifferential(proposal.name, proposal.likelihood, "model");
        return true;
      case "note":
        this.log({ atMin: at, actor: "model", type: "system.note", data: { text: proposal.text } });
        this.touch();
        return true;
      default:
        this.log({ atMin: at, actor: "engine", type: "model.rejected", data: { proposal } });
        return false;
    }
  }

  /** Record which debrief sections are still missing ([] = complete). Kept in
   *  the event history, so it survives between requests. */
  recordDebriefPending(pending: string[]): void {
    this.log({ atMin: this.state.timeElapsedMin, actor: "engine", type: "system.note", data: { debriefPending: pending } });
  }

  /** Sections the last debrief is still missing ([] if complete or never partial). */
  debriefPending(): string[] {
    const h = this.state.eventHistory;
    for (let i = h.length - 1; i >= 0; i--) {
      const p = (h[i].data as Record<string, unknown> | undefined)?.debriefPending;
      if (h[i].type === "system.note" && Array.isArray(p)) return p.map(String);
    }
    return [];
  }

  // ---- internals -----------------------------------------------------------

  private touch(): void { this.state.meta.updatedAtMin = this.state.timeElapsedMin; }

  private log(e: NewEvent): SimEvent {
    const ev = appendEvent(this.state.eventHistory, e);
    this.pending.push(ev);
    return ev;
  }

  /** A defensive snapshot (never hand the live object to callers that mutate). */
  snapshot(): PatientState { return clonePatientState(this.state); }
}

/** Flag abnormal IMAGING (X-ray/CT/MRI/ultrasound) so the Chart renders an
 *  illustrative picture — even for authored results that didn't set the flag.
 *  Never for ECG / labs / urine / micro (an image model can't draw those). */
function ensureImagingImageFlag(r: InvestigationResult): void {
  if (r.imageRequired) return;
  const cat = String(r.category ?? "").toLowerCase();
  if (cat === "ecg" || cat === "bloods" || cat === "urine" || cat === "micro" || cat === "other") return;
  const name = `${r.name ?? ""} ${r.key ?? ""}`.toLowerCase();
  if (/ecg|ekg|electrocardiogram|blood|serum|\burine\b|culture|swab|\bgas\b|\babg\b/.test(name)) return;
  const isImaging = ["xray", "ct", "mri", "ultrasound"].includes(cat) ||
    /x-?ray|\bct\b|\bmri\b|ultrasound|radiograph|\bscan\b|angiogra/.test(name);
  const status = String(r.status ?? "").toLowerCase();
  const abnormal = r.abnormal === true || r.critical === true || status === "abnormal";
  if (isImaging && abnormal) r.imageRequired = true;
}

/** Result of ordering an investigation (with turnaround/availability). */
export interface InvestigationOrderOutcome {
  available: boolean;
  pending: boolean;                 // true = ordered, result not yet available
  result?: InvestigationResult;     // present when available (data known; visibility gated by clock)
  readyAtMin?: number;
  reason?: string;                  // when unavailable
}

/** The Patient Agent's knowledge base — only what the patient could say. */
export interface PatientKnowledge {
  demographics: Demographics;
  persona: PatientPersona;
  presentingComplaint: string;
  answerable: Record<string, string>;  // honest history answers, keyed by domain
  symptoms: Symptom[];
  medications: Medication[];
  allergies: Allergy[];
  subjectiveStatus: string;            // how they feel now, in lay terms
}

/** A lay-terms sense of how the patient feels, derived deterministically from the
 *  disease model — the patient never knows their vitals or diagnosis. */
function subjectiveFromDisease(d: DiseaseModel): string {
  if (d.trajectory === "worsening") {
    return d.severity === "critical" || d.severity === "severe"
      ? "feeling a lot worse and frightened"
      : "feeling gradually worse";
  }
  if (d.trajectory === "improving") return "feeling a little better than before";
  return "feeling about the same as when this started";
}
