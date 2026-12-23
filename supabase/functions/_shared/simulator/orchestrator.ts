// =============================================================================
// Cortex — Orchestrator
//
// Coordinates the Simulation Engine and every agent/module:
//
//   student → [STT if voice] → classify intent → route to module/agent →
//   update Patient State → generate response → [TTS if voice] → student
//
// Guarantees: the Patient State is the single source of truth; deterministic
// clinical logic (exam/investigation/physiology/pharmacology) is kept separate
// from generative AI; no agent creates contradictory facts; every action + event
// is stored; models are selected through the Model Router and are replaceable
// without touching this file. LLM use is minimised (see intent.ts).
// =============================================================================

import type { EncounterStatus, ExamFinding, ExamTechnique, VitalSigns } from "./patient_state.ts";
import type { SimulationEngine } from "./engine.ts";
import type { InvestigationOrderOutcome } from "./engine.ts";
import type { ModelRouter, ModelRequest, ModelCallLog } from "./model_router.ts";
import type { SimStore } from "./store.ts";
import type { CaseRubric } from "./scoring.ts";
import type { EcgPattern } from "./ecg.ts";
import type { MedicationOrder, MedicationEvaluation } from "./pharmacology.ts";
import { classifyIntent, type StudentIntent } from "./intent.ts";

import { PatientAgent, type PatientAgentOutput, type PatientTurn } from "./agents/patient_agent.ts";
import { ClinicalTutorAgent, type TutorGuidance, type TutorDebrief, type TutorTrigger } from "./agents/tutor_agent.ts";
import { ClinicalReasoningAgent, type ClinicalReasoningAssessment } from "./agents/clinical_reasoning_agent.ts";
import { CognitiveBiasAgent, type BiasAnalysis } from "./agents/bias_agent.ts";
import { EvaluationEngine, type EvaluationResult, type PerformanceRecord } from "./agents/evaluator_agent.ts";

export interface OrchestratorDeps {
  engine: SimulationEngine;
  router: ModelRouter;
  rubric: CaseRubric;
  store?: SimStore;
  ttsEnabled?: boolean;
  /** Buffer the router fills via its onCall hook; flushed to the store on persist. */
  modelCalls?: ModelCallLog[];
}

export interface FinalReport {
  evaluation: EvaluationResult;                 // always present (deterministic core)
  reasoning?: ClinicalReasoningAssessment;      // best-effort (LLM)
  bias?: BiasAnalysis;                           // best-effort (LLM)
  tutorDebrief: TutorDebrief;                    // best-effort; empty if LLM unavailable
  /** Sections still missing, e.g. ["clinical_reasoning"] when that call failed
   *  even after its retry. The app shows the debrief now and asks for the rest
   *  with the `complete_debrief` action. Empty when the debrief is complete. */
  pending: string[];
}

const EMPTY_TUTOR_DEBRIEF: TutorDebrief = {
  strengths: [], mistakesByCategory: {}, missedByCategory: {},
  cognitiveBiases: [], keyLearningPoints: [], idealManagement: [], narrative: "",
};

export interface OrchestratorResponse {
  intent: StudentIntent["action"] | "escalation" | "referral" | "transfer";
  reply?: string;                          // text to speak/show the student
  patient?: PatientAgentOutput;
  examFindings?: ExamFinding[];
  investigation?: InvestigationOrderOutcome;
  differentialAdded?: string;
  diagnosis?: { correct: boolean };
  treatment?: MedicationEvaluation;
  tutor?: TutorGuidance;
  report?: FinalReport;
  audio?: { base64: string; mime: string };
  heardText?: string;                      // what STT transcribed from the student's speech
  voiceError?: string;                     // STT/TTS failure detail (text reply still returned)
  voiceTimings?: Record<string, number>;   // dev latency spans (SIM_DEBUG_TIMING)
  tutorError?: string;                     // tutor LLM failure detail (deterministic nudge still returned)
  phase: EncounterStatus;
}

/** Live "monitor" view for the immersive UI: vitals + everything gathered so far.
 *  Observable clinical data only — never hidden truth or the diagnosis. */
export interface MonitorSnapshot {
  patientName: string;
  chiefComplaint: string;
  vitals: VitalSigns;
  timeElapsedMin: number;
  status: EncounterStatus;
  examFindings: { system: string; finding: string; abnormal?: boolean }[];
  investigations: { name: string; result: string; abnormal?: boolean; critical?: boolean; pending?: boolean; etaMin?: number; category?: string; imageRequired?: boolean; imageGenerationPrompt?: string; imageUrl?: string; imageType?: string }[];
  differentials: string[];
  medications: string[];
  referrals: { specialties: string[]; note?: string }[];
  transfer?: { destination: string; handover: string };
  /** 0–100 — how much the patient currently trusts the doctor, driven by how well
   *  they're being managed (rises with good care, falls with harm/decline). */
  patientConfidence: number;
  latestPatientLine?: string;
  /** Full doctor/patient conversation so far (in order) — lets the client restore
   *  the on-screen transcript when an encounter is resumed after being left. */
  conversation: { speaker: string; text: string }[];
  /** Generalised bedside scores the case states (GCS, APGAR, AVPU, pain, NEWS2,
   *  BMI …), shown under the Live Monitor. GCS / pain follow the live vitals. */
  scores: { name: string; value: string; max?: number; detail?: string }[];
  /** How to draw lead II on the live monitor (drawing data only, no case text). */
  ecg?: EcgPattern;
  /** Chronological, student-facing event stream for the Chart's Timeline —
   *  ordered exactly as things happened (by event seq), so a question asked
   *  last appears last. */
  timeline: { title: string; detail: string; atMin: number }[];
}

export class Orchestrator {
  private readonly patient: PatientAgent;
  private readonly tutor: ClinicalTutorAgent;

  constructor(private readonly deps: OrchestratorDeps) {
    this.patient = new PatientAgent(deps.engine);
    this.tutor = new ClinicalTutorAgent(deps.engine);
  }

  private get engine() { return this.deps.engine; }
  private status(): EncounterStatus { return this.engine.getState().meta.status; }

  /** Live monitor snapshot for the immersive UI (persistent vitals strip + chart).
   *  Built from the central Patient State — observable data only. */
  snapshot(): MonitorSnapshot {
    const s = this.engine.getState();
    const now = s.timeElapsedMin;
    const latest = [...s.eventHistory].reverse().find((e) => e.type === "patient.utterance");
    return {
      patientName: s.demographics.name,
      chiefComplaint: s.presentingComplaint,
      vitals: s.vitals,
      timeElapsedMin: now,
      status: s.meta.status,
      examFindings: s.examFindings.map((f) => ({ system: f.system, finding: f.finding, abnormal: f.abnormal })),
      investigations: s.investigationResults.map((r) => ({
        name: r.name,
        result: typeof r.result === "string" ? r.result : JSON.stringify(r.result),
        abnormal: r.abnormal, critical: r.critical,
        pending: (r.resultedAtMin ?? 0) > now,
        etaMin: Math.max(0, (r.resultedAtMin ?? 0) - now),
        category: typeof r.category === "string" ? r.category : undefined,
        imageRequired: r.imageRequired,
        imageGenerationPrompt: r.imageGenerationPrompt,
        imageUrl: r.imageUrl,
        imageType: r.imageType,
      })),
      differentials: s.differentials.map((d) => d.name),
      medications: s.medications.map((m) => m.name),
      referrals: (s.referrals ?? []).map((r) => ({ specialties: r.specialties, note: r.note })),
      transfer: s.transfer ? { destination: s.transfer.destination, handover: s.transfer.handover } : undefined,
      patientConfidence: this.patientConfidence(),
      latestPatientLine: latest ? String((latest.data as { text?: string }).text ?? "") : undefined,
      conversation: this.conversation().map((t) => ({ speaker: t.speaker, text: t.text })),
      timeline: this.buildTimeline(),
      scores: this.liveScores(),
      ecg: this.engine.getCaseTruth().ecg,
    };
  }

  /** The case's clinical scores, with GCS / pain updated from the live vitals
   *  (the physiology engine moves them as the patient worsens or improves). */
  private liveScores(): MonitorSnapshot["scores"] {
    const s = this.engine.getState();
    const base = this.engine.getCaseTruth().clinicalScores ?? [];
    const out = base.map((sc) => {
      const live = sc.name === "GCS" ? s.vitals.gcs : sc.name === "Pain score" ? s.vitals.painScore : undefined;
      if (live === undefined || live === null) return { ...sc };
      const v = String(Math.round(live));
      // Keep the E/V/M breakdown only while the total is unchanged.
      return v === sc.value ? { ...sc } : { ...sc, value: v, detail: undefined };
    });
    return out;
  }

  /** How much the patient trusts the doctor right now, 0–100. This is about how the
   *  DOCTOR treats and talks to them — NOT how the patient happens to feel (a sick
   *  patient is anxious by default, and that must not, on its own, sink the bar).
   *  It rises when the doctor asks relevant, caring questions and manages the case
   *  well; it falls when the doctor is irrelevant, cold, alarming ("you might die"),
   *  or harmful. Deterministic from the Patient State + rubric; never reveals truth. */
  private patientConfidence(): number {
    const s = this.engine.getState();
    const r = this.deps.rubric;
    const lc = (x: string) => x.toLowerCase();
    let c = 52; // the patient starts cautiously — it's the doctor's job to earn trust

    const qTexts = (s.student.questions ?? []).map((q) => lc(q.text ?? "")).filter(Boolean);

    // --- GOOD, RELEVANT QUESTIONING (the main way trust is EARNED) ----------------
    // Each distinct clinical topic the doctor covers makes the patient feel properly
    // listened to and taken seriously. Thorough, on-point history → confidence climbs.
    const topics: string[][] = [
      ["pain", "hurt", "ache", "sore", "discomfort"],
      ["when", "start", "began", "onset", "how long", "duration", "since", "first notice"],
      ["where", "site", "location", "point to", "which part"],
      ["radiat", "spread", "move", "travel", "go anywhere"],
      ["how bad", "severe", "rate", "scale", "0 to 10", "intensity"],
      ["better", "worse", "aggravat", "reliev", "trigger", "bring it on", "ease"],
      ["associat", "other symptom", "anything else", "nausea", "vomit", "fever", "cough", "breath", "dizz", "sweat"],
      ["past", "previous", "medical history", "had this before", "diagnosed", "conditions"],
      ["medicat", "medicine", "tablet", "pills", "taking any", "drugs"],
      ["allerg"],
      ["family", "parents", "mother", "father", "runs in", "hereditary", "siblings"],
      ["smoke", "alcohol", "drink", "occupation", "work", "social", "diet", "exercise", "live with"],
    ];
    let relevant = 0;
    for (const grp of topics) if (qTexts.some((t) => grp.some((k) => t.includes(k)))) relevant++;
    c += Math.min(30, relevant * 3);

    // Covering the case's KEY / red-flag questions — the right, targeted questions.
    const elicited = new Set((s.history ?? []).map((h) => lc(h.domain)));
    const asked = qTexts.join(" | ");
    const critQ = r.criticalQuestions ?? [];
    if (critQ.length) {
      const covered = critQ.filter((it) => {
        const d = lc(it.domain ?? it.id);
        return elicited.has(d) || asked.includes(d.replace(/_/g, " ")) ||
          (it.matches ?? []).some((m) => asked.includes(lc(m)));
      }).length;
      c += Math.min(12, (covered / critQ.length) * 12);
    }

    // --- EMPATHY / REASSURANCE (a warm, human bedside manner) ---------------------
    const empathy = ["how are you feeling", "how do you feel", "understand", "i'm here", "im here",
      "we'll help", "we will help", "don't worry", "do not worry", "we'll take care", "take care of you",
      "good hands", "we'll figure", "we can treat", "it's treatable", "get you better", "look after you",
      "sorry to hear", "that sounds", "must be", "you're safe", "we'll sort", "reassure", "it's going to be okay",
      "going to be ok", "we'll look into", "let's find out", "thank you for telling"];
    const warmth = qTexts.filter((t) => empathy.some((k) => t.includes(k))).length;
    c += Math.min(12, warmth * 4);

    // --- COLD / ALARMING / UNPROFESSIONAL TALK (tanks trust) ---------------------
    const harmfulTalk = ["you might die", "you will die", "you're going to die", "you are going to die",
      "gonna die", "you could die", "no cure", "cannot be cured", "can't be cured", "incurable",
      "no hope", "hopeless", "nothing we can do", "nothing i can do", "nothing can be done", "terminal",
      "you won't survive", "you will not survive", "won't make it", "give up", "too late", "it's fatal",
      "you're dying", "shut up", "stupid", "your fault", "don't care"];
    const scary = qTexts.filter((t) => harmfulTalk.some((k) => t.includes(k))).length;
    c -= scary * 30;   // one cruel or frightening line and trust collapses

    // Lots of off-topic questions (neither relevant nor caring) erode confidence —
    // the patient feels the doctor isn't focused on their problem.
    const offTopic = qTexts.filter((t) =>
      !topics.some((g) => g.some((k) => t.includes(k))) &&
      !empathy.some((k) => t.includes(k)) &&
      !harmfulTalk.some((k) => t.includes(k))).length;
    c -= Math.min(10, offTopic * 1.5);

    // --- MANAGEMENT (acting competently also builds trust) -----------------------
    const givenMeds = (s.medications ?? []).map((m) => lc(m.name));
    const appr = (r.appropriateManagement ?? []).filter((a) =>
      givenMeds.some((m) => m.includes(lc(a)) || lc(a).includes(m))).length;
    c += Math.min(16, appr * 7);
    const harmful = (s.student.errors ?? []).filter((e) => e.harmful || e.category === "safety").length;
    c -= harmful * 22;
    const dangerous = (r.dangerousTreatments ?? []).filter((d) =>
      givenMeds.some((m) => m.includes(lc(d)) || lc(d).includes(m))).length;
    c -= dangerous * 16;
    const dx = lc((s.confirmedDiagnosis ?? "").trim());
    if (dx && r.correctDiagnosis) {
      const t = lc(r.correctDiagnosis);
      c += (dx === t || dx.includes(t) || t.includes(dx)) ? 8 : -8;
    }
    // Mild examination/investigation bonus (being thorough and hands-on).
    c += Math.min(6, (s.examFindings ?? []).length * 2);
    c += Math.min(6, (s.student.investigations ?? []).length * 1.5);

    return Math.max(3, Math.min(100, Math.round(c)));
  }

  /** One chronological stream of student-facing events, in the exact order they
   *  occurred (eventHistory is appended with a monotonic seq). */
  private buildTimeline(): { title: string; detail: string; atMin: number }[] {
    const s = this.engine.getState();
    const out: { title: string; detail: string; atMin: number }[] = [];
    if (s.presentingComplaint) out.push({ title: "Patient presentation", detail: s.presentingComplaint, atMin: 0 });
    const str = (v: unknown) => (v == null ? "" : String(v));
    for (const e of s.eventHistory) {
      const d = e.data as Record<string, unknown>;
      switch (e.type) {
        case "student.question":
          out.push({ title: "You asked", detail: str(d.text), atMin: e.atMin }); break;
        case "patient.utterance":
          out.push({ title: "Patient said", detail: str(d.text), atMin: e.atMin }); break;
        case "engine.exam.result": {
          const fs = Array.isArray(d.findings)
            ? (d.findings as { finding?: string }[]).map((f) => f.finding).filter(Boolean).join(" ") : "";
          out.push({ title: `Examined ${str(d.system)}`.trim(), detail: fs, atMin: e.atMin }); break;
        }
        case "student.investigation.order": {
          const name = s.investigationResults.find((r) => r.key === d.key)?.name ?? str(d.key);
          out.push({ title: `Ordered ${name}`, detail: "", atMin: e.atMin }); break;
        }
        case "engine.investigation.result": {
          const r = d.result as { name?: string; result?: unknown } | undefined;
          const name = r?.name ?? str(d.key);
          const val = typeof r?.result === "string" ? r.result : (r?.result != null ? JSON.stringify(r.result) : "");
          out.push({ title: `Result: ${name}`, detail: val, atMin: e.atMin }); break;
        }
        case "student.treatment": {
          const label = str(d.drug) || str((d.order as { rawDrug?: string } | undefined)?.rawDrug) || "treatment";
          out.push({ title: `Gave ${label}`, detail: "", atMin: e.atMin }); break;
        }
        case "student.differential":
          out.push({ title: "Differential", detail: str(d.name), atMin: e.atMin }); break;
        case "student.diagnosis":
          out.push({ title: "Diagnosis", detail: str(d.name), atMin: e.atMin }); break;
        case "student.referral": {
          const specs = Array.isArray(d.specialties) ? (d.specialties as unknown[]).map(str).filter(Boolean).join(", ") : "";
          out.push({ title: `Referred to ${specs}`.trim(), detail: str(d.note), atMin: e.atMin }); break;
        }
        case "student.transfer":
          out.push({ title: `Transferred to ${str(d.destination)}`, detail: str(d.handover), atMin: e.atMin }); break;
        case "student.escalation":
          out.push({ title: "Escalated", detail: str(d.value), atMin: e.atMin }); break;
      }
    }
    return out;
  }
  private nlu() {
    return (req: ModelRequest) => this.deps.router.run("nlu", req);
  }

  // ---- Voice front-door -----------------------------------------------------

  async handleVoice(audio: Uint8Array, mime: string): Promise<OrchestratorResponse> {
    let text = "";
    try {
      const r = await this.deps.router.transcribe(audio, mime);               // STT
      text = (r.text ?? "").trim();
    } catch (e) {
      return { intent: "unknown", reply: "Sorry, I couldn't make out what you said — try again, or type it.",
               heardText: "", voiceError: `stt: ${String(e)}`, phase: this.status() };
    }
    if (!text) {
      return { intent: "unknown", reply: "Sorry, I didn't catch that — could you say it again?",
               heardText: "", phase: this.status() };
    }
    const res = await this.handleText(text);
    res.heardText = text;                                                      // so the client can show what it heard
    return this.maybeSpeak(res);                                              // TTS (best-effort)
  }

  /** Low-latency voice turn: STT → patient (STREAMING) → the reply's sentences are
   *  emitted via `onSentence` as they form, so the caller can synthesize + stream
   *  audio while generation continues. The clinical recording / physiology / persist
   *  are IDENTICAL to handleVoice — only delivery is streamed. Returns the final
   *  structured result (heardText + full reply) once complete. */
  async handleVoiceStreaming(audio: Uint8Array, mime: string, onSentence: (s: string) => void,
                             heardOverride?: string): Promise<OrchestratorResponse> {
    const tSttStart = Date.now();
    let text = "";
    // Client-side streaming STT: when the client already transcribed the speech
    // live, it sends the text and we skip server STT entirely (no audio upload, no
    // STT latency). Everything after this point is identical to the audio path.
    if (heardOverride && heardOverride.trim()) {
      text = heardOverride.trim();
    } else {
      try {
        text = ((await this.deps.router.transcribe(audio, mime)).text ?? "").trim();
      } catch (e) {
        return { intent: "unknown", reply: "Sorry, I couldn't make out what you said — try again, or type it.",
                 heardText: "", voiceError: `stt: ${String(e)}`, phase: this.status() };
      }
    }
    const sttMs = Date.now() - tSttStart;
    if (!text) {
      return { intent: "unknown", reply: "Sorry, I didn't catch that — could you say it again?",
               heardText: "", phase: this.status() };
    }
    if (this.status() === "intro") this.engine.transitionTo("history");
    this.engine.recordQuestion(text);

    // ---- Stage spans (dev): STT → Gemini first token → first text to TTS ------
    const tGem = Date.now();
    let ttftMs = -1, firstTextMs = -1;
    const timedSentence = (s: string) => { if (firstTextMs < 0) firstTextMs = Date.now() - tGem; onSentence(s); };
    let out;
    try {
      out = await this.patient.respondStreaming(
        { question: text, conversation: this.conversation() },
        timedSentence,
        () => { if (ttftMs < 0) ttftMs = Date.now() - tGem; },
      );
    } catch (e) {
      console.error("patient.respondStreaming failed", String(e));
      const dbg = Deno.env.get("SIM_DEBUG_TIMING") ? `  [debug: ${String(e).slice(0, 220)}]` : "";
      out = { reply: "Sorry doctor… give me a moment, could you ask me that again?" + dbg,
              emotion: "anxious", revealed: [] as string[], answered: false, outOfScope: false };
      timedSentence(out.reply);
    }
    const geminiMs = Date.now() - tGem;
    for (const key of out.revealed) this.engine.recordHistoryElicited(key);
    this.engine.recordPatientUtterance(out.reply, out.emotion);
    this.advancePhysiology();
    await this.persist();
    return { intent: "ask_patient", reply: out.reply, patient: out, heardText: text, phase: this.status(),
             voiceTimings: { sttMs, ttftMs, firstTextMs, geminiMs } };
  }

  /** Speak arbitrary text aloud (e.g. the debrief) — TTS only, on demand. */
  async speak(text: string): Promise<OrchestratorResponse> {
    const t = (text ?? "").trim();
    if (!t) return { intent: "unknown", phase: this.status() };
    try {
      const { audio, mime } = await this.deps.router.synthesize(t);
      return { intent: "unknown", reply: t, audio: { base64: bytesToBase64(audio), mime }, phase: this.status() };
    } catch (e) {
      console.error("TTS (speak) failed:", String(e));
      return { intent: "unknown", reply: t, voiceError: `tts: ${String(e)}`, phase: this.status() };
    }
  }

  /** Voice question for Dr. Vix (the mentor): STT → tutor → TTS. */
  async handleMentorVoice(audio: Uint8Array, mime: string): Promise<OrchestratorResponse> {
    let text = "";
    try {
      text = ((await this.deps.router.transcribe(audio, mime)).text ?? "").trim();
    } catch (e) {
      return { intent: "request_help", reply: "Sorry, I couldn't hear that — try again, or type your question.",
               heardText: "", voiceError: `stt: ${String(e)}`, phase: this.status() };
    }
    const res = await this.tutorTurn("student_asked_for_help", text || undefined);
    res.heardText = text;
    return this.maybeSpeak(res);
  }

  private async maybeSpeak(res: OrchestratorResponse): Promise<OrchestratorResponse> {
    if (this.deps.ttsEnabled && res.reply) {
      try {
        const { audio, mime } = await this.deps.router.synthesize(res.reply);
        res.audio = { base64: bytesToBase64(audio), mime };
      } catch (e) {
        console.error("TTS (maybeSpeak) failed:", String(e));
        res.voiceError = `tts: ${String(e)}`;   // keep the text reply even if speech synthesis fails
      }
    }
    return res;
  }

  // ---- Text / free-input front-door ----------------------------------------

  async handleText(text: string): Promise<OrchestratorResponse> {
    let intent = await classifyIntent(text, { phase: this.status(), nlu: this.nlu() });
    // The "Ask the patient" composer must ALWAYS address the patient — the tutor
    // (Dr. Vix) is only reachable through the explicit "Ask Dr. Vix" action. So a
    // help/hint classification here is treated as a patient question, never a
    // mentor turn (otherwise odd/meta input like "how can I help you" would be
    // answered by the mentor instead of the patient).
    if (intent.action === "request_help" || intent.action === "request_hint") {
      intent = { action: "ask_patient", text };
    }
    const res = await this.route(intent);
    await this.persist();
    return res;
  }

  /** ACT "order anything" search: free text is a COMMAND (examine / order / treat
   *  / diagnose …), never a patient question. */
  async handleCommand(text: string): Promise<OrchestratorResponse> {
    const intent = await classifyIntent(text, { phase: this.status(), nlu: this.nlu(), commandMode: true });
    const res = intent.action === "ask_patient"
      ? { intent: "unknown" as const, reply: `I couldn't turn “${text}” into an order. Try a test, drug, examination or diagnosis.`, phase: this.status() }
      : await this.route(intent);
    await this.persist();
    return res;
  }

  /** Escalate: senior review / admission / emergency call. Recorded as a decision. */
  escalate(value: string): OrchestratorResponse {
    this.engine.recordEscalation(value);
    return { intent: "escalation", reply: `Escalation recorded: ${value}.`, phase: this.status() };
  }

  /** Refer the patient to one or more specialty teams, with an optional referral
   *  note. Recorded as decisions + an event so it feeds the management/disposition
   *  scoring and shows on the Chart timeline. */
  refer(specialties: string[], note?: string): OrchestratorResponse {
    const list = (specialties ?? []).map((s) => s.trim()).filter(Boolean);
    if (!list.length) return { intent: "referral", reply: "Pick at least one specialty to refer to.", phase: this.status() };
    this.engine.recordReferral(list, note);
    const named = list.join(", ");
    return { intent: "referral", reply: `Referral sent to ${named}${note && note.trim() ? " with your note" : ""}.`, phase: this.status() };
  }

  /** Transfer a critical patient to a higher-care unit, with an ISBAR handover.
   *  The terminal disposition that substitutes for discharge; the case is ended
   *  separately (the UI sends `transfer` then `end`). Recorded for scoring. */
  transfer(destination: string, handover: string): OrchestratorResponse {
    const dest = (destination ?? "").trim();
    const note = (handover ?? "").trim();
    if (!dest) return { intent: "transfer", reply: "Choose a unit to transfer the patient to.", phase: this.status() };
    if (!note) return { intent: "transfer", reply: "Add an ISBAR handover before transferring.", phase: this.status() };
    this.engine.recordTransfer(dest, note);
    return { intent: "transfer", reply: `Patient transferred to ${dest} with your handover.`, phase: this.status() };
  }

  private async route(intent: StudentIntent): Promise<OrchestratorResponse> {
    switch (intent.action) {
      case "ask_patient":   return this.askPatient(intent.text);
      case "examine":       return this.examine(intent.system, intent.technique);
      case "investigate": {
        // Asked for in conversation: the player reads the picture first, so don't say the finding.
        const res = await this.investigate(intent.key), r = res.investigation?.result;
        return r?.imageUrl ? { ...res, reply: `${r.name} is done. You can look at it in the Chart, under Imaging.` } : res;
      }
      case "differential":  return this.differential(intent.name);
      case "diagnose":      return this.diagnose(intent.name);
      case "treat":         return this.treat(intent.order);
      case "advance_time":  return this.advanceTime(intent.minutes);
      case "request_help":  return this.tutorTurn("student_asked_for_help");
      case "request_hint":  return this.tutorTurn("hint_requested");
      case "end_case":      return { intent: "end_case", report: await this.end(), phase: this.status() };
      case "unknown":       return { intent: "unknown", reply: "Sorry, I didn't catch that. You can ask the patient, examine, order a test, or state a diagnosis.", phase: this.status() };
    }
  }

  // ---- Structured entry points (UI can call these directly, bypassing NL) ---

  /** Patient conversation → Patient Agent (Gemini Flash). Records the question and
   *  which history domains the patient disclosed (so scoring is exact). */
  async askPatient(text: string): Promise<OrchestratorResponse> {
    if (this.status() === "intro") this.engine.transitionTo("history");
    this.engine.recordQuestion(text);

    // A transient model failure must NOT crash the whole turn (which would 502 the
    // encounter). Degrade gracefully to an in-character line and keep going.
    let out;
    try {
      out = await this.patient.respond({ question: text, conversation: this.conversation() });
    } catch (e) {
      console.error("patient.respond failed", String(e));
      // In debug mode, surface the real reason on-screen so the failure is diagnosable.
      const dbg = Deno.env.get("SIM_DEBUG_TIMING") ? `  [debug: ${String(e).slice(0, 220)}]` : "";
      out = { reply: "Sorry doctor… give me a moment, could you ask me that again?" + dbg,
              emotion: "anxious", revealed: [] as string[], answered: false, outOfScope: false };
    }
    for (const key of out.revealed) this.engine.recordHistoryElicited(key);
    this.engine.recordPatientUtterance(out.reply, out.emotion);
    this.advancePhysiology();
    return { intent: "ask_patient", reply: out.reply, patient: out, phase: this.status() };
  }

  /** Examination → deterministic Examination Engine (no LLM). */
  examine(system: string, technique?: ExamTechnique, maneuver?: string): OrchestratorResponse {
    if (this.status() === "history") this.engine.transitionTo("examination");
    const findings = this.engine.performExamination(system, technique, maneuver);
    this.advancePhysiology();
    return { intent: "examine", examFindings: findings, reply: findings.map((f) => f.finding).join(" ") || "No abnormality detected.", phase: this.status() };
  }

  /** Investigation → deterministic Investigation Engine, or the LLM Investigation
   *  Result Engine for tests the case didn't author (inferred from scenario +
   *  guidelines). Results are still stored/logged/scored identically. */
  async investigate(key: string): Promise<OrchestratorResponse> {
    if (this.status() === "examination") this.engine.transitionTo("investigations");
    const outcome = await this.engine.orderInvestigation(key);
    const reply = !outcome.available ? (outcome.reason ?? "That investigation isn't available.")
      : outcome.pending ? `Ordered ${key} — results in about ${Math.max(0, (outcome.readyAtMin ?? 0) - this.engine.getState().timeElapsedMin)} min.`
      : resultText(outcome);
    this.advancePhysiology();
    return { intent: "investigate", investigation: outcome, reply, phase: this.status() };
  }

  /** Several investigations ordered at once (the app's "order selected tests").
   *  Independent LLM-inferred results are generated in parallel; each test is then
   *  ordered in sequence through the same investigate() path as a single order. */
  async investigateMany(keys: string[], parallel = true): Promise<OrchestratorResponse & { results: (OrchestratorResponse & { key: string })[] }> {
    const seen = new Set<string>();
    const list = keys.map((k) => String(k ?? "").trim()).filter((k) => k && !seen.has(k.toLowerCase()) && seen.add(k.toLowerCase()));
    if (parallel) this.engine.prefetchInvestigations(list);
    const results: (OrchestratorResponse & { key: string })[] = [];
    for (const key of list) results.push({ key, ...(await this.investigate(key)) });
    return { intent: "investigate", results, reply: results.map((r) => r.reply).filter(Boolean).join("\n"), phase: this.status() };
  }

  differential(name: string): OrchestratorResponse {
    this.engine.recordDifferential(name);
    return { intent: "differential", differentialAdded: name, reply: `Added ${name} to your differential.`, phase: this.status() };
  }

  diagnose(name: string): OrchestratorResponse {
    if (this.status() !== "treatment" && this.status() !== "debrief") this.engine.transitionTo("diagnosis");
    const r = this.engine.submitDiagnosis(name);
    this.advancePhysiology();
    return { intent: "diagnose", diagnosis: r, reply: "Diagnosis recorded.", phase: this.status() };
  }

  /** Treatment → deterministic Pharmacology Engine (validate → effect). No LLM. */
  treat(order: MedicationOrder): OrchestratorResponse {
    if (this.status() === "diagnosis") this.engine.transitionTo("treatment");
    const evaluation = this.engine.administerMedication(order);
    // Not given (wrong route) → no trajectory change either way.
    if (!evaluation.notGiven) this.applyTreatmentTrajectory(order, evaluation);   // correct tx → improving, harmful → worsening
    const reply = !evaluation.recognised ? `${order.rawDrug} administered.`
      : evaluation.notGiven
        ? `${evaluation.spec?.generic ?? order.rawDrug} isn't given ${order.route ?? "that way"} — not given. Choose ${evaluation.spec?.routes.join(" or ") ?? "another route"}.`
      : evaluation.harmful || !evaluation.safe ? `Careful — ${evaluation.spec?.generic ?? order.rawDrug} may be unsafe here.`
      : `${evaluation.spec?.generic ?? order.rawDrug} given.`;
    this.advancePhysiology();
    return { intent: "treat", treatment: evaluation, reply, phase: this.status() };
  }

  /** A little sim-time passes on every action, so vitals visibly drift along the
   *  current trajectory — worsening while untreated/mismanaged, improving once the
   *  right treatment is given. The monitor + vitals strip re-render from these. */
  private advancePhysiology(): void {
    this.engine.advanceTime(2);
  }

  /** Case rubric decides direction: a treatment it calls appropriate turns the
   *  patient around; a dangerous/harmful one worsens them; anything else is neutral. */
  private applyTreatmentTrajectory(order: MedicationOrder, evaluation: MedicationEvaluation): void {
    const names = [order.rawDrug, evaluation.spec?.generic]
      .filter((s): s is string => typeof s === "string" && s.length > 0)
      .map((s) => s.toLowerCase());
    const hit = (list?: string[]) => (list ?? []).some((a) => {
      const x = a.toLowerCase();
      return names.some((n) => n.includes(x) || x.includes(n));
    });
    if (evaluation.harmful || hit(this.deps.rubric.dangerousTreatments)) this.engine.setTrajectory("worsening");
    else if (hit(this.deps.rubric.appropriateManagement)) this.engine.setTrajectory("improving");
    // Unrecognised / neutral drug: leave the current trajectory unchanged.
  }

  advanceTime(minutes: number): OrchestratorResponse {
    this.engine.advanceTime(minutes);
    const v = this.engine.getState().vitals;
    return { intent: "advance_time", reply: `${minutes} min pass. HR ${v.hr ?? "?"}, BP ${v.sbp ?? "?"}/${v.dbp ?? "?"}, SpO₂ ${v.spo2 ?? "?"}%.`, phase: this.status() };
  }

  /** Dr. Vix (the mentor / tutor). If the LLM fails, fall back to a deterministic,
   *  case-specific nudge so the mentor is always useful — and surface the error. */
  async tutorTurn(trigger: TutorTrigger, studentMessage?: string): Promise<OrchestratorResponse> {
    const intent = trigger === "hint_requested" ? "request_hint" as const : "request_help" as const;
    try {
      const guidance = await this.tutor.guide({ trigger, studentMessage, remaining: this.remainingSteps() });
      if (!guidance.message || !guidance.message.trim()) throw new Error("empty tutor reply");
      return { intent, tutor: guidance, reply: guidance.message, phase: this.status() };
    } catch (e) {
      return { intent, reply: this.deterministicNudge(), tutorError: String(e), phase: this.status() };
    }
  }

  /** Case-correct next steps the student has NOT done yet — derived from the
   *  rubric + what they've done so far. Feeds Dr. Vix so "what should I do next?"
   *  gets a concrete, case-specific answer (and grounds the offline fallback). */
  private remainingSteps(): Record<string, unknown> {
    const s = this.engine.getState();
    const r = this.deps.rubric;
    const norm = (x: string) => x.toLowerCase().trim();
    const examsDone = new Set((s.examFindings ?? []).map((f) => norm(f.system)));
    const invDone = new Set((s.student?.investigations ?? []).map((i) => norm(i.key)));
    const askedText = (s.student?.questions ?? []).map((q) => norm(q.text)).join(" | ");
    const missingExams = (r.indicatedExams ?? []).map((i) => i.label).filter((l) => !examsDone.has(norm(l)));
    const missingInv = (r.indicatedInvestigations ?? []).map((i) => i.label).filter((l) => !invDone.has(norm(l)));
    const missingHistory = (r.criticalQuestions ?? []).map((i) => i.label).filter((l) => !askedText.includes(norm(l)));
    return {
      phase: s.meta.status,
      historyTaken: (s.student?.questions ?? []).length > 0,
      examined: examsDone.size > 0,
      investigationsOrdered: invDone.size > 0,
      treatmentStarted: (s.medications ?? []).length > 0,
      referralsMade: (s.referrals ?? []).flatMap((x) => x.specialties),
      missingKeyHistory: missingHistory.slice(0, 6),
      missingIndicatedExams: missingExams.slice(0, 6),
      missingIndicatedInvestigations: missingInv.slice(0, 6),
      appropriateManagement: (r.appropriateManagement ?? []).slice(0, 6),
      appropriateReferrals: (r.appropriateReferrals ?? []).slice(0, 6),
    };
  }

  /** A helpful next-step hint built purely from the case state + rubric (no LLM) —
   *  used when the tutor model is unavailable. */
  private deterministicNudge(): string {
    const rem = this.remainingSteps() as {
      historyTaken: boolean; examined: boolean; treatmentStarted: boolean;
      missingKeyHistory: string[]; missingIndicatedExams: string[]; missingIndicatedInvestigations: string[];
    };
    const v = this.engine.getState().vitals;
    const parts: string[] = [];
    if ((v.hr ?? 0) > 120 || (v.sbp ?? 999) < 100 || (v.spo2 ?? 100) < 92) {
      parts.push("Look at the vitals first — the patient is unstable, so stabilise them before anything else.");
    }
    if (!rem.historyTaken) {
      parts.push("You haven't taken a history yet — start by asking about the presenting complaint and its key features.");
    } else if (!rem.examined) {
      parts.push(rem.missingIndicatedExams.length
        ? `Next, examine the patient — start with ${rem.missingIndicatedExams.slice(0, 2).join(" and ")}.`
        : "Next, examine the patient — a focused, systematic examination.");
    } else if (rem.missingIndicatedInvestigations.length) {
      parts.push(`Useful tests you haven't ordered yet: ${rem.missingIndicatedInvestigations.slice(0, 3).join(", ")}.`);
    } else if (!rem.treatmentStarted) {
      parts.push("You've gathered a lot — now think about what treatment this patient needs right now.");
    }
    if (rem.historyTaken && rem.missingKeyHistory.length && parts.length < 2) {
      parts.push(`It's also worth asking about: ${rem.missingKeyHistory.slice(0, 2).join(", ")}.`);
    }
    if (!parts.length) parts.push("Weigh your top differentials and pick the single most important next step. What is the most dangerous thing you must not miss?");
    return parts.slice(0, 2).join(" ");
  }

  /** End of simulation → reasoning + bias analysis → deterministic evaluation →
   *  tutor debrief. Persists the performance record for longitudinal tracking. */
  async end(): Promise<FinalReport> {
    this.engine.transitionTo("debrief");
    // Each LLM step is best-effort — the deterministic scorecard must always
    // return even if no reasoning/bias/tutor model is available (e.g. no credit).
    // Reasoning + bias are independent → run them together, then evaluation +
    // tutor debrief (both depend on reasoning/bias) together. Halves the wait.
    const [reasoning, bias] = await Promise.all([
      safe(() => new ClinicalReasoningAgent(this.engine).assess()),
      safe(() => new CognitiveBiasAgent(this.engine).analyze()),
    ]);
    const evaluator = new EvaluationEngine(this.engine, this.persistPerformance());
    const [evaluation, tutorDebrief] = await Promise.all([
      evaluator.evaluate({ rubric: this.deps.rubric, reasoning, bias }),
      safe(() => this.tutor.debrief({ reasoning, bias })).then((d) => d ?? EMPTY_TUTOR_DEBRIEF),
    ]);
    // Reasoning failed even after its 30 s + retry: save the debrief as partial
    // so the app can finish it later (`completeDebrief`).
    const pending = reasoning ? [] : ["clinical_reasoning"];
    if (pending.length) this.engine.recordDebriefPending(pending);
    this.engine.transitionTo("ended");
    await this.persist();
    // Mark the encounter COMPLETED server-side so the one-free-case limit can tell
    // a finished case from an abandoned one. Best-effort — never fail the debrief.
    const endStore = this.deps.store;
    if (endStore?.markCompleted) {
      try { await endStore.markCompleted(this.engine.getState().encounterId); }
      catch (e) { console.error(JSON.stringify({ level: "error", event: "sim_mark_completed_failed", msg: String(e).slice(0, 200) })); }
    }
    return { evaluation, reasoning, bias, tutorDebrief, pending };
  }

  /** Finish a debrief that `end()` saved partial: re-run the clinical-reasoning
   *  assessment (same 30 s + one retry), then the bias analysis, evaluation and
   *  tutor debrief that build on it. The performance record was already saved by
   *  `end()` (scores don't depend on reasoning), so it is not saved twice.
   *  Returns null when nothing is pending. */
  async completeDebrief(): Promise<FinalReport | null> {
    if (!this.engine.debriefPending().length) return null;
    const [reasoning, bias] = await Promise.all([
      safe(() => new ClinicalReasoningAgent(this.engine).assess()),
      safe(() => new CognitiveBiasAgent(this.engine).analyze()),
    ]);
    const evaluator = new EvaluationEngine(this.engine, undefined);
    const [evaluation, tutorDebrief] = await Promise.all([
      evaluator.evaluate({ rubric: this.deps.rubric, reasoning, bias }),
      safe(() => this.tutor.debrief({ reasoning, bias })).then((d) => d ?? EMPTY_TUTOR_DEBRIEF),
    ]);
    const pending = reasoning ? [] : ["clinical_reasoning"];
    this.engine.recordDebriefPending(pending);
    await this.persist();
    return { evaluation, reasoning, bias, tutorDebrief, pending };
  }

  // ---- helpers -------------------------------------------------------------

  /** Reconstruct the doctor/patient transcript from the persisted event log. */
  private conversation(): PatientTurn[] {
    const turns: PatientTurn[] = [];
    for (const e of this.engine.getState().eventHistory) {
      if (e.type === "student.question") turns.push({ speaker: "doctor", text: String(e.data.text ?? "") });
      else if (e.type === "patient.utterance") turns.push({ speaker: "patient", text: String(e.data.text ?? "") });
    }
    return turns;
  }

  private persistPerformance(): ((r: PerformanceRecord) => Promise<void>) | undefined {
    const store = this.deps.store;
    return store?.savePerformance ? (r) => store.savePerformance!(r as unknown as Record<string, unknown>) : undefined;
  }

  /** Store state + new events + model-call telemetry. Called after every turn. */
  /** Save the current Patient State + events. `handleText`/`handleCommand` call
   *  this automatically; the edge function calls it after structured actions so
   *  exam/investigation/treatment results persist and accumulate in the chart. */
  async persist(): Promise<void> {
    const store = this.deps.store;
    if (!store) return;
    const state = this.engine.getState();
    await store.saveState(state as Parameters<SimStore["saveState"]>[0]);
    const events = this.engine.drainPendingEvents();
    if (events.length) await store.appendEvents(state.encounterId, events);
    // Model-call telemetry. The shared `modelCalls` array is NOT emptied: the edge
    // function meters (charges credits for) every call in it after the turn. We only
    // remember how many were already recorded so repeated persists don't duplicate.
    const calls = this.deps.modelCalls;
    if (calls && calls.length > this.recordedCalls && (store.recordModelCalls || store.recordModelCall)) {
      const fresh = calls.slice(this.recordedCalls) as unknown as Record<string, unknown>[];
      this.recordedCalls = calls.length;
      try {
        if (store.recordModelCalls) await store.recordModelCalls(state.encounterId, fresh);
        else for (const c of fresh) await store.recordModelCall!(state.encounterId, c);
      } catch (e) {
        console.error(JSON.stringify({ level: "error", event: "sim_model_calls_write_failed", msg: String(e).slice(0, 200) }));
      }
    }
  }

  /** How many of deps.modelCalls have been written to telemetry already. */
  private recordedCalls = 0;
}

/** Run a best-effort async step; swallow failures so the deterministic core
 *  (scoring, state) always completes even when an LLM role is unavailable. */
async function safe<T>(fn: () => Promise<T>): Promise<T | undefined> {
  try { return await fn(); } catch { return undefined; }
}

function resultText(outcome: InvestigationOrderOutcome): string {
  const r = outcome.result;
  if (!r) return "Result pending.";
  return typeof r.result === "string" ? r.result : JSON.stringify(r.result);
}

function bytesToBase64(bytes: Uint8Array): string {
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin);
}
