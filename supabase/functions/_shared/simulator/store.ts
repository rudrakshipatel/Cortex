// =============================================================================
// Cortex Simulation Engine — Persistence Abstraction
//
// The engine depends on this interface, not on Supabase, so it stays pure and
// testable. The concrete Supabase-backed implementation lives in runtime.ts.
// =============================================================================

import type { PatientState } from "./patient_state.ts";
import type { SimEvent } from "./events.ts";
import type { CaseTruth } from "./deterministic.ts";

export interface LoadedCase {
  id: string;
  truth: CaseTruth;
}

export interface SimStore {
  /** Ground truth for a case (from simulator_cases.truth). */
  loadCase(caseId: string): Promise<LoadedCase | null>;
  /** The central Patient State for an encounter, if one exists yet. */
  loadState(encounterId: string): Promise<PatientState | null>;
  /** Upsert the whole Patient State (single source of truth). */
  saveState(state: PatientState): Promise<void>;
  /** Append new events to the encounter's immutable log. */
  appendEvents(encounterId: string, events: SimEvent[]): Promise<void>;
  /** Record model-call telemetry (cost/latency), for evaluation + ops. */
  recordModelCall?(encounterId: string, log: Record<string, unknown>): Promise<void>;
  /** Batch form of recordModelCall (one DB round-trip). Preferred when present. */
  recordModelCalls?(encounterId: string, logs: Record<string, unknown>[]): Promise<void>;
  /** Persist a finished encounter's performance for longitudinal analysis and
   *  personalisation of future cases. */
  savePerformance?(record: Record<string, unknown>): Promise<void>;
  /** Mark an encounter COMPLETED (status=completed) when it ends. Lets server-side
   *  gating (e.g. the one-free-case limit) distinguish a completed case from an
   *  abandoned one. */
  markCompleted?(encounterId: string): Promise<void>;
}
