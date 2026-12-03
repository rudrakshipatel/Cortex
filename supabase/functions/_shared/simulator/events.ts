// =============================================================================
// Cortex Simulation Engine — Event Log
//
// Every meaningful thing that happens in an encounter is appended here as an
// immutable event. This is the complete record the evaluator/debrief agents read
// (prompt: "Maintain complete event logs for evaluation"). Pure data + helpers.
// =============================================================================

export type EventActor = "student" | "patient" | "engine" | "model" | "system";

export type EventType =
  // student inputs
  | "student.question"
  | "student.examination"
  | "student.investigation.order"
  | "student.differential"
  | "student.diagnosis"
  | "student.treatment"
  | "student.referral"
  | "student.transfer"
  | "student.escalation"
  | "student.advance_time"
  // deterministic engine outputs
  | "engine.exam.result"
  | "engine.investigation.result"
  | "engine.physiology.tick"
  | "engine.pharmacology.effect"
  | "engine.state.transition"
  | "engine.error.detected"
  // model activity (routed via the Model Router)
  | "model.request"
  | "model.response"
  | "model.rejected"      // output rejected for contradicting Patient State
  // patient/system
  | "patient.utterance"
  | "system.note";

export interface SimEvent {
  id: string;             // uuid
  seq: number;            // monotonically increasing within the encounter
  atMin: number;          // sim-clock minute
  wallTs: string;         // ISO wall-clock, for latency/telemetry
  actor: EventActor;
  type: EventType;
  /** Structured payload. For model events this carries {role, spec, usage, …};
   *  for student events the raw input; for engine events the resolved fact. */
  data: Record<string, unknown>;
  /** Optional scoring signal captured at event time (deterministic). */
  scoreDelta?: number;
}

export interface NewEvent {
  atMin: number;
  actor: EventActor;
  type: EventType;
  data?: Record<string, unknown>;
  scoreDelta?: number;
}

/** Appends an event to a log, assigning seq + timestamps. Returns the event. */
export function appendEvent(
  log: SimEvent[],
  e: NewEvent,
  idFactory: () => string = cryptoRandomId,
): SimEvent {
  const seq = log.length === 0 ? 1 : log[log.length - 1].seq + 1;
  const ev: SimEvent = {
    id: idFactory(),
    seq,
    atMin: e.atMin,
    wallTs: new Date().toISOString(),
    actor: e.actor,
    type: e.type,
    data: e.data ?? {},
    scoreDelta: e.scoreDelta,
  };
  log.push(ev);
  return ev;
}

export function eventsByType(log: SimEvent[], type: EventType): SimEvent[] {
  return log.filter((e) => e.type === type);
}

export function totalScoreDelta(log: SimEvent[]): number {
  return log.reduce((sum, e) => sum + (e.scoreDelta ?? 0), 0);
}

/** crypto.randomUUID is available in Deno and modern runtimes. */
export function cryptoRandomId(): string {
  return crypto.randomUUID();
}
