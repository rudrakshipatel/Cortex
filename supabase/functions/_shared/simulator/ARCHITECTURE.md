# Cortex Simulation Engine — Architecture

The core of Cortex's clinical simulation: one central **Patient State**, a **Model
Router** that abstracts every AI model behind a role, deterministic clinical
systems that never touch an LLM, and a **Core Engine** that orchestrates them and
keeps a complete event log. Agents are built on top of this in later prompts.

## 1. Architecture overview

```
                        ┌─────────────────────────────────────────┐
                        │            SimulationEngine              │
                        │  (owns Patient State, sim clock, events) │
                        └───────────────┬──────────────────────────┘
              deterministic (no LLM)    │      routed (LLM, guarded)
        ┌───────────────────────────────┼───────────────────────────────┐
        ▼                               ▼                               ▼
 DeterministicSystems           Patient State (SoT)              ModelRouter
 • exam findings                • demographics, vitals,          • role → ModelSpec
 • investigation results          history, results, disease,     • patient_conversation → Gemini Flash
 • physiology (vitals)            differentials, meds,           • clinical_reasoning → GPT-5 mini
 • pharmacology                    student actions, event log     • bias_analysis     → GPT-5 mini
        │                               ▲                         • clinical_tutor    → Claude Sonnet 5 / GPT-5
        │  write facts                  │ read (safe view)        • evaluation        → GPT-5 mini
        └───────────────────────────────┘                         • stt / tts         → dedicated
                                                                  └── providers: OpenAI · Gemini · Anthropic
```

Key invariant: **an LLM can never contradict the Patient State.** Clinical facts
are produced only by the deterministic systems and written to state by the engine.
Models read a *safe view* (no hidden truth) and may only submit **soft proposals**
from a whitelist (`add_differential`, `note`); anything else is impossible by
construction.

## 2. Patient State schema (`patient_state.ts`)

Single source of truth per encounter. Sections: `demographics`,
`presentingComplaint`, `history`, `symptoms`, `hidden` (server-only ground
truth), `vitals` + `vitalsHistory`, `examFindings`, `investigationResults`,
`differentials`, `confirmedDiagnosis`, `disease` (severity + progression),
`medications`, `allergies`, `contraindications`, `timeElapsedMin`,
`student.{questions,examinations,investigations,decisions,errors}`,
`eventHistory`, `meta.{status,createdAtMin,updatedAtMin}`.

- `createPatientState(input)` builds a fresh state.
- `toSafeView(state)` strips `hidden` + `eventHistory` — the only shape a
  conversation model ever sees.
- `clonePatientState(state)` for defensive snapshots.

## 3. Model Router (`model_router.ts`, `providers.ts`)

Agents request a **role**, never a model. `defaultRoleConfig(env)` maps each role
to a `ModelSpec { provider, model, … }`, every id overridable by an env var
(`SIM_MODEL_CONVERSATION`, `SIM_MODEL_REASONING`, …) so a model can be retargeted
with zero code change. Providers (`OpenAI`, `Gemini`, `Anthropic` text; OpenAI
STT/TTS) implement one interface each; adding a provider is one adapter + one
registry entry. `router.run(role, req)` returns `{ text, json?, usage }`; JSON
mode is requested per-provider for structured outputs.

## 4. Agent communication flow

1. Student acts (asks / examines / orders / decides).
2. Engine logs a `student.*` event.
3. **Deterministic** actions → `DeterministicSystems` resolve the fact from case
   truth + state → engine writes it to state and logs an `engine.*` event.
4. **Reasoning/teaching** actions (later agents) → agent builds a request from the
   safe view → `engine.invokeModel(role, req)` routes it and logs
   `model.request`/`model.response` → agent returns a result and may
   `engine.applyProposal(...)` (validated) to nudge soft state.
5. Everything is appended to `eventHistory`; the evaluator/debrief read the full
   log at the end.

## 5. Database structure

- `simulator_cases.truth` — authored ground truth (adapted to `CaseTruth`).
- `simulator_patient_state.state` (jsonb) — the central Patient State blob.
- `simulator_encounter_events.payload` (jsonb) — full `SimEvent`; `event_type`
  and `score_delta` stay as columns for cheap queries.
- `simulator_model_calls` — per-call telemetry (role/spec/latency/usage).

All owner-read via RLS; only the service-role engine writes. See
`supabase/simulator_engine.sql` (additive; run after `simulator.sql`).

## 6. API / interface definitions

- `SimulationEngine` — `advanceTime`, `performExamination`, `orderInvestigation`,
  `prescribeMedication`, `recordDifferential`, `submitDiagnosis`, `recordQuestion`,
  `transitionTo`, `invokeModel`, `applyProposal`, `getState`, `getSafeView`,
  `drainPendingEvents`.
- `DeterministicSystems` — `resolveExam`, `resolveInvestigation`,
  `physiologyTick`, `pharmacology`.
- `ModelRouter` — `run`, `transcribe`, `synthesize`, `spec`.
- `SimStore` — `loadCase`, `loadState`, `saveState`, `appendEvents`,
  `recordModelCall`.

## 7. The Orchestrator (`orchestrator.ts`, `intent.ts`)

The single coordinator for a turn:

```
student → [STT if voice] → classifyIntent → route → update Patient State
        → generate response → [TTS if voice] → persist → student
```

`classifyIntent` (intent.ts) is deterministic-first and LLM-frugal: exam/
investigation via the catalog, treatment via the drug database, diagnosis /
differential / help / time / end by pattern — a plain patient question never
triggers a classification call, and only a genuinely ambiguous command falls
back to the cheap `nlu` role once. The `Orchestrator` routes each intent:

| intent | module/agent | LLM? |
|---|---|---|
| ask_patient | Patient Agent | Gemini Flash |
| examine / investigate | Examination/Investigation Engine | none (deterministic) |
| treat | Pharmacology Engine | none |
| advance_time | Physiology Engine | none |
| differential / diagnose | Engine (deterministic correctness) | none |
| request_help / hint | Clinical Tutor | Claude Sonnet 5 (trigger-gated) |
| end_case | Reasoning + Bias + Evaluation + Tutor debrief | GPT-5 mini ×3 + Sonnet |

After every turn it persists state + new events + model-call telemetry; on
`end_case` it also stores the performance record. Structured JSON flows between
every component; deterministic clinical logic never touches an LLM.

## 8. Folder structure

```
supabase/functions/_shared/simulator/
  patient_state.ts   Patient State schema + persona + factory + safe view
  events.ts          Event log types + helpers
  model_router.ts    roles, specs, router, default strategy (env-overridable)
  providers.ts       OpenAI / Gemini / Anthropic adapters + OpenAI STT/TTS
  clinical.ts        Examination + Investigation Engine (catalog, no LLM)
  physiology.ts      Physiology Engine (vitals, deterioration, complications)
  pharmacology.ts    Pharmacology Engine (drug DB, validation, effects)
  deterministic.ts   CaseTruth + DeterministicSystems facade
  scoring.ts         Deterministic Scoring Engine (12 categories + rubric)
  store.ts           persistence interface (pure)
  engine.ts          Core Simulation Engine (state owner + invariants)
  intent.ts          Intent classification (deterministic-first, LLM-frugal)
  orchestrator.ts    Orchestrator (coordinates engine + all agents)
  runtime.ts         Deno/Supabase wiring: router, Supabase store, adapters
  agents/
    patient_agent.ts          Patient conversation (Gemini Flash)
    pathway.ts                Decision-pathway compiler
    clinical_reasoning_agent.ts  Reasoning assessment (GPT-5 mini)
    bias_agent.ts             Cognitive-bias analysis (GPT-5 mini)
    tutor_agent.ts            Socratic tutor + debrief (Claude Sonnet 5)
    evaluator_agent.ts        Evaluation (deterministic score + LLM prose)
  index.ts           public API barrel
  ARCHITECTURE.md    this document
supabase/simulator_engine.sql   additive schema (patient state, events, model
                                calls, performance)
```
