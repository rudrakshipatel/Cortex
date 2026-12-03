// =============================================================================
// Cortex — Intent Classification
//
// Maps a student's free-text/voice turn onto ONE intended action, then the
// Orchestrator routes it. Deterministic-first and LLM-frugal: exam/investigation
// use the catalog matcher, treatments use the drug database, and diagnosis /
// differential / help / time / end are detected by pattern. A plain question to
// the patient NEVER triggers a classification model call — only a genuinely
// ambiguous command falls back to the cheap `nlu` role once.
// =============================================================================

import type { EncounterStatus, ExamTechnique } from "./patient_state.ts";
import type { ModelRequest } from "./model_router.ts";
import { interpretDeterministic, interpretRequest } from "./clinical.ts";
import { parseMedicationDeterministic, MEDICATION_DATABASE, type MedicationOrder } from "./pharmacology.ts";

export type StudentIntent =
  | { action: "ask_patient"; text: string }
  | { action: "examine"; system: string; technique?: ExamTechnique }
  | { action: "investigate"; key: string }
  | { action: "differential"; name: string }
  | { action: "diagnose"; name: string }
  | { action: "treat"; order: MedicationOrder }
  | { action: "advance_time"; minutes: number }
  | { action: "request_help" }
  | { action: "request_hint" }
  | { action: "end_case" }
  | { action: "unknown"; text: string };

export type NluInvoke = (req: ModelRequest) => Promise<{ json?: unknown }>;

export interface IntentContext {
  phase: EncounterStatus;
  nlu?: NluInvoke;   // wired to the Model Router `nlu` role (Gemini Flash)
  /** True for the ACT "order anything" search box: free text is a COMMAND, not a
   *  patient question, so it never defaults to ask_patient. */
  commandMode?: boolean;
}

const TREAT_VERB = /\b(give|prescribe|start|administer|treat with|load|bolus|commence|initiate|push|hang|stat)\b/;

function containsKnownDrug(lt: string): boolean {
  return MEDICATION_DATABASE.some((m) =>
    lt.includes(m.id) || lt.includes(m.generic.toLowerCase()) || m.aliases.some((a) => lt.includes(a)));
}

function cleanName(s: string): string {
  return s.replace(/[?."'!]+$/g, "").replace(/\s+/g, " ").trim();
}

export async function classifyIntent(text: string, ctx: IntentContext): Promise<StudentIntent> {
  const t = text.trim();
  const lt = t.toLowerCase();
  if (!t) return { action: "unknown", text };

  // 1. End the case
  if (/\b(end|finish|complete|conclude|wrap up)\b.*\b(case|encounter|simulation)\b|\bi'?m done\b|\bthat'?s all\b/.test(lt)) {
    return { action: "end_case" };
  }
  // 2. Help / hint
  if (/\bhint\b/.test(lt)) return { action: "request_hint" };
  if (/\b(help|i'?m stuck|stuck|what should i do|what do i do next|i don'?t know what)\b/.test(lt)) {
    return { action: "request_help" };
  }
  // 3. Advance time
  const tm = lt.match(/\b(?:wait|advance|pass|skip|after|in)\b[^0-9]{0,12}(\d+)\s*(min|minute|hour|hr)/);
  if (tm) return { action: "advance_time", minutes: Number(tm[1]) * (tm[2].startsWith("h") ? 60 : 1) };

  // 4. Diagnosis — explicit statement wins over any fuzzy exam substring match.
  const dx = t.match(/(?:my |final )?diagnos(?:is|e)(?: is|:| as| with)?\s+(.+)/i) ||
    t.match(/i (?:think|believe|reckon)(?: it'?s| this is| the diagnosis is)\s+(.+)/i);
  if (dx) return { action: "diagnose", name: cleanName(dx[1]) };

  // 5. Differential
  const ddx = t.match(/(?:differentials?(?:\s+(?:include|are|is))?:?|could be|might be|consider|possibly)\s+(.+)/i);
  if (ddx) return { action: "differential", name: cleanName(ddx[1]) };

  // 6. Treatment — only when a treat verb AND a recognised drug are present (no LLM)
  if (TREAT_VERB.test(lt) && containsKnownDrug(lt)) {
    return { action: "treat", order: parseMedicationDeterministic(t) };
  }

  // 7. Talk-to-patient. In the history/intro phase, or for any natural-language
  //    question, route to the patient BEFORE the fuzzy exam/investigation matcher
  //    — otherwise a history question like "how frequent is the pain?" can be
  //    mis-read as an examination. Explicit commands (steps 1–6) already won.
  const looksLikeQuestion = /\?\s*$/.test(t) ||
    /^(do|does|did|have|has|had|are|is|was|were|when|where|what|why|how|can|could|any|tell me|have you|do you)\b/.test(lt);
  if (!ctx.commandMode && (ctx.phase === "history" || ctx.phase === "intro" || looksLikeQuestion)) {
    return { action: "ask_patient", text: t };
  }

  // 8. Deterministic exam / investigation (no LLM here) — for bare commands
  //    outside the history phase, e.g. "chest x-ray" or "auscultate the heart".
  const det = interpretDeterministic(t);
  if (det.kind === "exam" && det.system) return { action: "examine", system: det.system, technique: det.technique };
  if (det.kind === "investigation" && det.key) return { action: "investigate", key: det.key };

  // 9. Last resort: one cheap NLU call to disambiguate a non-question command
  if (ctx.nlu) {
    const req = await interpretRequest(t, ctx.nlu);
    if (req.kind === "exam" && req.system) return { action: "examine", system: req.system, technique: req.technique };
    if (req.kind === "investigation" && req.key) return { action: "investigate", key: req.key };
  }
  // Fall back to treating it as patient conversation.
  return { action: "ask_patient", text: t };
}
