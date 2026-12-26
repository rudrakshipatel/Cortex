/** Runs a model call that must return a JSON object. An unreadable answer is
 *  asked for ONCE more, so a marking round is never lost to one bad answer.
 *  (Failed calls are already retried by the model router.) Tests: readable_test.ts */
export async function readableJson(
  call: () => Promise<{ json?: unknown; text: string }>,
  onUnreadable: (attempt: number, length: number) => void = () => {},
): Promise<Record<string, unknown>> {
  for (let attempt = 1; ; attempt++) {
    const r = await call();
    let value: unknown = r.json;
    if (value === undefined || value === null) { try { value = JSON.parse(r.text); } catch { /* below */ } }
    if (value && typeof value === "object" && !Array.isArray(value)) return value as Record<string, unknown>;
    onUnreadable(attempt, r.text.length);
    if (attempt === 2) throw new Error("the model's answer was unreadable twice");
  }
}
