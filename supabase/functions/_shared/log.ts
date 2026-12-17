// =============================================================================
// Structured server logging. One JSON object per line → searchable in the
// Supabase Edge Function logs (Dashboard → Edge Functions → Logs, or the
// `function_logs` source). Never log secrets, tokens, audio, or free text the
// user typed — ids, counts, codes and durations only.
// =============================================================================

export type LogLevel = "info" | "warn" | "error";

const SECRET_KEYS = /authorization|token|secret|password|api[_-]?key|audio|b64|base64|email/i;

/** Strip anything that looks secret / bulky before it is logged. */
export function scrub(fields: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(fields)) {
    if (SECRET_KEYS.test(k)) continue;
    if (typeof v === "string") out[k] = v.replace(/key=[^&\s"]+/gi, "key=REDACTED").slice(0, 300);
    else out[k] = v;
  }
  return out;
}

export function logEvent(level: LogLevel, event: string, fields: Record<string, unknown> = {}): void {
  const line = JSON.stringify({ level, event, ts: new Date().toISOString(), ...scrub(fields) });
  if (level === "error") console.error(line);
  else if (level === "warn") console.warn(line);
  else console.log(line);
}

export const errText = (e: unknown) => String((e as { message?: string })?.message ?? e).slice(0, 300);
