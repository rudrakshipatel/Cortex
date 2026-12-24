// =============================================================================
// Curion — Make Your Own Cases: Gemini calls (JSON out, optional PDF in).
// Model: USER_CASE_MODEL (default gemini-3.8-flash), then USER_CASE_FALLBACK_MODEL
// (default gemini-2.5-flash) if that model fails. Every call's token usage is
// returned so the case can be charged at real cost (only when it succeeds).
// =============================================================================

import type { ExtraSpend } from "../credits.ts";
import { parseLoose } from "./logic.ts";

const GEMINI = "https://generativelanguage.googleapis.com";
const INLINE_LIMIT = 9 * 1024 * 1024;   // raw bytes; base64 adds a third (Gemini's inline cap is 20 MB)

export type Part = { text: string } | { inline_data: { mime_type: string; data: string } }
  | { file_data: { mime_type: string; file_uri: string } };

export function models(): string[] {
  return [Deno.env.get("USER_CASE_MODEL") ?? "gemini-3.8-flash",
          Deno.env.get("USER_CASE_FALLBACK_MODEL") ?? "gemini-2.5-flash"];
}

function b64(bytes: Uint8Array): string {
  let bin = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) bin += String.fromCharCode(...bytes.subarray(i, i + chunk));
  return btoa(bin);
}

/** The PDF as a request part: inline when small, otherwise through the Files API.
 *  Files API uploads expire on Gemini's side after 48 h; we also delete ours at the end. */
export async function pdfPart(key: string, bytes: Uint8Array, name: string): Promise<{ part: Part; fileName?: string }> {
  if (bytes.length <= INLINE_LIMIT) return { part: { inline_data: { mime_type: "application/pdf", data: b64(bytes) } } };
  const start = await fetch(`${GEMINI}/upload/v1beta/files?key=${key}`, {
    method: "POST",
    signal: AbortSignal.timeout(30_000),
    headers: {
      "X-Goog-Upload-Protocol": "resumable", "X-Goog-Upload-Command": "start",
      "X-Goog-Upload-Header-Content-Length": String(bytes.length), "X-Goog-Upload-Header-Content-Type": "application/pdf",
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ file: { display_name: name.slice(0, 100) } }),
  });
  const url = start.headers.get("x-goog-upload-url");
  if (!start.ok || !url) throw new Error(`gemini upload start ${start.status}`);
  const up = await fetch(url, {
    method: "POST",
    signal: AbortSignal.timeout(60_000),
    headers: { "Content-Length": String(bytes.length), "X-Goog-Upload-Offset": "0", "X-Goog-Upload-Command": "upload, finalize" },
    body: new Blob([bytes as BlobPart]),
  });
  const file = (await up.json())?.file;
  if (!up.ok || !file?.uri) throw new Error(`gemini upload ${up.status}`);
  for (let i = 0; i < 30 && file.state && file.state !== "ACTIVE"; i++) {
    await new Promise((r) => setTimeout(r, 2000));
    const s = await (await fetch(`${GEMINI}/v1beta/${file.name}?key=${key}`)).json();
    file.state = s?.state;
    if (file.state === "FAILED") throw new Error("gemini file processing failed");
  }
  return { part: { file_data: { mime_type: "application/pdf", file_uri: file.uri } }, fileName: file.name };
}

export async function deleteGeminiFile(key: string, name?: string): Promise<void> {
  if (!name) return;
  try { await fetch(`${GEMINI}/v1beta/${name}?key=${key}`, { method: "DELETE", signal: AbortSignal.timeout(10_000) }); }
  catch { /* expires on its own */ }
}

export interface JsonCall {
  system: string;
  parts: Part[];
  maxTokens?: number;
  temperature?: number;
  timeoutMs?: number;
  /** Override the model list (e.g. a fast model for the spelling check). */
  models?: string[];
}

/** One JSON generation, trying each model in turn. `timeoutMs` covers ALL attempts, so
 *  a step never outlives the 150 s limit on a call; the fallback model is only tried when
 *  there is still time for an answer. Usage of every attempt that reported tokens is
 *  added to `spend` (a failed attempt we were billed for counts). */
export async function geminiJSON(key: string, call: JsonCall, spend: ExtraSpend[]):
    Promise<{ json: Record<string, unknown>; model: string }> {
  let lastErr: unknown = null;
  const total = call.timeoutMs ?? 130_000;
  const deadline = Date.now() + total;
  for (const model of call.models ?? models()) {
    const left = deadline - Date.now();
    if (lastErr && left < Math.min(20_000, total / 2)) break;
    try {
      const res = await fetch(`${GEMINI}/v1beta/models/${model}:generateContent?key=${key}`, {
        method: "POST",
        signal: AbortSignal.timeout(Math.max(1, left)),
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          systemInstruction: { parts: [{ text: call.system }] },
          contents: [{ role: "user", parts: call.parts }],
          generationConfig: {
            temperature: call.temperature ?? 0.5,
            maxOutputTokens: call.maxTokens ?? 16384,
            responseMimeType: "application/json",
          },
        }),
      });
      const data = await res.json();
      const u = data?.usageMetadata;
      if (u) {
        spend.push({ kind: "tokens", model, inputTokens: u.promptTokenCount ?? 0,
                     outputTokens: (u.candidatesTokenCount ?? 0) + (u.thoughtsTokenCount ?? 0) });
      }
      if (!res.ok) throw new Error(`gemini ${model} ${res.status}: ${JSON.stringify(data).slice(0, 240)}`);
      const text = (data?.candidates?.[0]?.content?.parts ?? []).map((p: { text?: string }) => p.text ?? "").join("");
      if (!text.trim()) throw new Error(`gemini ${model}: empty answer (${data?.candidates?.[0]?.finishReason ?? "?"})`);
      return { json: parseLoose(text), model };
    } catch (e) {
      lastErr = e;
    }
  }
  throw lastErr ?? new Error("gemini failed");
}
