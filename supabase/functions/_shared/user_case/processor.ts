// =============================================================================
// Curion — Make Your Own Cases: the Curion Case Studio's doc-processor
// (studio.curion.health). Two calls, both server-to-server with the processor's
// bearer token (DOC_PROCESSOR_URL + DOC_PROCESSOR_TOKEN secrets; never in the app):
//   • /v1/evidence/retrieve — targeted File Search over the indexed Harrison
//     volumes AND the library's indexed guidelines. guideline_documents is always
//     empty, so the web is NEVER searched for player cases.
//   • /v1/cases/review — the Studio's independent clinical QA of a case against
//     the passages it was written from.
// =============================================================================

import type { EvidenceResult } from "./logic.ts";

/** Below the 150 s limit on a call, so a slow answer is handled instead of killing the step. */
const STEP_TIMEOUT_MS = 130_000;

export class ProcessorError extends Error {
  constructor(public code: string, message: string) { super(message); }
}

export function processorConfigured(): boolean {
  return !!(Deno.env.get("DOC_PROCESSOR_URL") && Deno.env.get("DOC_PROCESSOR_TOKEN"));
}

async function post(path: string, payload: unknown, timeoutMs: number): Promise<unknown> {
  const base = Deno.env.get("DOC_PROCESSOR_URL");
  const token = Deno.env.get("DOC_PROCESSOR_TOKEN");
  if (!base || !token) throw new ProcessorError("not_configured", "The library service isn't configured.");
  let res: Response;
  try {
    res = await fetch(new URL(path, base), {
      method: "POST",
      signal: AbortSignal.timeout(timeoutMs),
      headers: { "content-type": "application/json", authorization: `Bearer ${token}` },
      body: JSON.stringify(payload),
    });
  } catch (e) {
    const timedOut = e instanceof Error && e.name === "TimeoutError";
    throw new ProcessorError(timedOut ? "timeout" : "unreachable", timedOut ? "The library took too long." : "The library couldn't be reached.");
  }
  const body = await res.json().catch(() => null) as Record<string, unknown> | null;
  if (!res.ok) {
    const d = body?.detail as { code?: string; message?: string } | undefined;
    throw new ProcessorError(d?.code ?? `http_${res.status}`, d?.message ?? `The library answered ${res.status}.`);
  }
  return body;
}

export async function retrieveEvidence(o: { storeName: string; topic: string; harrisonIds: string[] }): Promise<EvidenceResult> {
  const body = await post("/v1/evidence/retrieve", {
    store_name: o.storeName,
    topic: o.topic.slice(0, 200),
    specialty: null,
    textbook_document_ids: o.harrisonIds.slice(0, 20),
    include_guidelines: true,          // the library's indexed guidelines
    guideline_documents: [],           // never web guidelines
    analyze: false,                    // the case writer reads the passages itself
  }, STEP_TIMEOUT_MS) as EvidenceResult | null;
  if (!body || !Array.isArray(body.passages) || !Array.isArray(body.domains)) {
    throw new ProcessorError("bad_response", "The library returned an unexpected answer.");
  }
  return body;
}

export interface ReviewResult {
  model?: string;
  verdict: "ready_for_human_review" | "changes_required" | "blocked_critical_safety";
  has_critical_safety_error: boolean;
  overall_score?: number;
  critical_errors: { field_path: string; description: string; safety_critical: boolean }[];
  corrections: { field_path: string; current_text: string; current_text_found?: boolean; corrected_text: string; priority: string }[];
  input_tokens?: number;
  output_tokens?: number;
}

export async function reviewCase(o: {
  caseRow: Record<string, unknown>; specialty: string; topic: string; audience: string; evidence: EvidenceResult;
}): Promise<ReviewResult> {
  const passages = o.evidence.passages.map((p) => ({
    id: p.id, source_family: p.source_family ?? null,
    source_name: p.source?.source_name ?? null, edition: p.source?.edition ?? null,
    publication_year: p.source?.publication_year ?? null, chapter: p.source?.chapter ?? null,
    section: p.source?.section ?? null, pdf_pages: p.pages?.pdf_pages ?? [], printed_pages: p.pages?.printed_pages ?? [],
    text: p.text,
  }));
  const body = await post("/v1/cases/review", {
    case: o.caseRow,
    case_type: "simulator",
    specialty: o.specialty.slice(0, 80),
    topic: o.topic.slice(0, 200),
    target_audience: o.audience.slice(0, 40),
    evidence: { topic: o.evidence.topic, passages, missing_evidence: o.evidence.missing_evidence ?? [], conflicts: o.evidence.conflicts ?? [] },
  }, STEP_TIMEOUT_MS) as ReviewResult | null;
  if (!body || typeof body.verdict !== "string") throw new ProcessorError("bad_response", "The safety check returned an unexpected answer.");
  return body;
}
