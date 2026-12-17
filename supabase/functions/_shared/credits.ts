// =============================================================================
// Curion — AI credit metering (shared by every AI edge function)
//
// 1 credit = US$0.01 of real AI cost, no markup. Each function:
//   1. calls `creditGate()` BEFORE spending AI  → 402 `insufficient_credits` if empty
//   2. collects what it spent (ModelCallLog[] from the router, or raw usage)
//   3. calls `chargeCredits()` with the USD cost priced from public.ai_price_list
//
// The SQL side (supabase/credits.sql) spends free monthly credits first, then
// purchased ones, and never lets the balance go negative.
// =============================================================================

import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";
import type { ModelCallLog } from "./simulator/model_router.ts";
import { logEvent } from "./log.ts";
import { rpcWithTimeout } from "./sim_guard.ts";

export interface GateResult {
  /** The gate RPC failed/timed out; values are defaults, not the user's real balance. */
  degraded?: boolean;
  allowed: boolean;
  /** false → this call is free (non-Pro user on the one free simulator case). */
  charge: boolean;
  isPro: boolean;
  balance: number;
  /** true → allowed only because a case for this user started < 24 h ago (may run below 0). */
  inCase?: boolean;
}

/** A unit of AI spend that isn't a router call (direct API fetches). */
export interface ExtraSpend {
  kind: "tokens" | "tts" | "stt" | "image";
  model?: string;       // text/image model id, or STT/TTS provider name
  inputTokens?: number;
  outputTokens?: number;
  chars?: number;
  seconds?: number;
  images?: number;
}

export const insufficientCredits = () =>
  new Response(JSON.stringify({
    error: "insufficient_credits",
    message: "You're out of Credits. Top up to keep going.",
  }), { status: 402, headers: { "Content-Type": "application/json" } });

// ---- Prices (cached per isolate for 5 minutes) ------------------------------

let priceCache: { at: number; map: Map<string, number> } | null = null;

/** Built-in fallback if the price table can't be read (mirrors credits.sql). */
const FALLBACK: Record<string, number> = {
  "default:in": 0.0000003, "default:out": 0.0000025,
  "tts:default": 0.00011, "stt:default": 0.0001, "image:default": 0.011,
};

export async function loadPrices(service: SupabaseClient): Promise<Map<string, number>> {
  if (priceCache && Date.now() - priceCache.at < 5 * 60_000) return priceCache.map;
  const map = new Map<string, number>(Object.entries(FALLBACK));
  const { data, error } = await service.from("ai_price_list").select("key, usd");
  if (error) console.error("credits: price list", error.message);
  for (const r of data ?? []) map.set(String(r.key), Number(r.usd));
  priceCache = { at: Date.now(), map };
  return map;
}

const price = (p: Map<string, number>, key: string, fallbackKey: string) =>
  p.get(key) ?? p.get(fallbackKey) ?? FALLBACK[fallbackKey] ?? 0;

/** USD cost of one spend item. */
export function costOf(item: ExtraSpend, p: Map<string, number>): number {
  switch (item.kind) {
    case "tokens": {
      const m = item.model ?? "default";
      return (item.inputTokens ?? 0) * price(p, `${m}:in`, "default:in")
           + (item.outputTokens ?? 0) * price(p, `${m}:out`, "default:out");
    }
    case "tts":   return (item.chars ?? 0) * price(p, `tts:${item.model ?? ""}`, "tts:default");
    case "stt":   return (item.seconds ?? 0) * price(p, `stt:${item.model ?? ""}`, "stt:default");
    case "image": return (item.images ?? 1) * price(p, `image:${item.model ?? ""}`, "image:default");
  }
}

/** Convert router call logs into spend items. Failed calls still count when the
 *  provider reported usage (it billed us); otherwise they're free. */
export function spendFromCalls(calls: ModelCallLog[]): ExtraSpend[] {
  const out: ExtraSpend[] = [];
  for (const c of calls) {
    const u = c.usage;
    if (!u) continue;
    if (c.role === "tts") {
      if (u.chars) out.push({ kind: "tts", model: c.spec.provider, chars: u.chars });
    } else if (c.role === "stt") {
      if (u.audioSeconds) out.push({ kind: "stt", model: c.spec.provider, seconds: u.audioSeconds });
    } else if (u.inputTokens || u.outputTokens) {
      out.push({ kind: "tokens", model: c.spec.model, inputTokens: u.inputTokens, outputTokens: u.outputTokens });
    }
  }
  return out;
}

// ---- Gate + charge -----------------------------------------------------------

export async function creditGate(
  service: SupabaseClient, userId: string, caseId?: string | null,
): Promise<GateResult> {
  const { data, error } = await rpcWithTimeout(service, "credits_gate", { p_user: userId, p_case: caseId ?? null });
  if (error || !data) {
    // Can't read the balance: don't kill a running case, but mark it degraded.
    // The request guard then still bounds AI use (its own DB check, or the
    // in-memory budget if the DB is unreachable) and the overdraft check runs
    // because charge stays true. The charge afterwards still records the spend.
    logEvent("warn", "credits_gate_unavailable", { user_id: userId, code: error?.code, msg: error?.message });
    return { allowed: true, charge: true, isPro: false, balance: 0, degraded: true };
  }
  return {
    allowed: !!data.allowed, charge: data.charge !== false,
    isPro: !!data.is_pro, balance: Number(data.balance ?? 0), inCase: !!data.in_case,
  };
}

/** Price the spend and deduct it. Never throws — metering must not break a turn.
 *
 *  `ref` ties the charge to a simulation. A request-scoped ref
 *  ("<encounter_id>:<request_id>[:part]") is charged AT MOST ONCE via
 *  credits_charge_once, so a retried / replayed request can't be billed twice,
 *  and a transient DB failure is retried once (safe because it's idempotent).
 *  Without that migration, or for legacy refs, it falls back to credits_charge. */
export async function chargeCredits(
  service: SupabaseClient,
  userId: string,
  feature: string,
  spend: { calls?: ModelCallLog[]; extra?: ExtraSpend[] },
  ref?: string | null,
): Promise<{ usd: number; balance?: number; duplicate?: boolean; failed?: boolean }> {
  let usd = 0;
  try {
    const items = [...spendFromCalls(spend.calls ?? []), ...(spend.extra ?? [])];
    if (!items.length) return { usd: 0 };
    const prices = await loadPrices(service);
    usd = items.reduce((s, it) => s + costOf(it, prices), 0);
    if (usd <= 0) return { usd: 0 };
    const meta = summarize(items);
    const args = { p_user: userId, p_usd: Number(usd.toFixed(8)), p_feature: feature, p_ref: ref ?? null, p_meta: meta };
    const once = !!ref && ref.includes(":");
    for (let attempt = 0; attempt < (once ? 2 : 1); attempt++) {
      // The idempotent path gets a timeout (a stuck DB call must not hold the user's
      // response); retrying it is safe because the ref is charged at most once.
      let { data, error } = once
        ? await rpcWithTimeout(service, "credits_charge_once", args, 8000)
        : await service.rpc("credits_charge", args);
      if (error && once && isMissingFunction(error)) {
        // Migration not applied yet → legacy, non-idempotent charge (exactly today's behaviour).
        ({ data, error } = await service.rpc("credits_charge", args));
        if (!error) return { usd, balance: Number(data?.total ?? 0) };
        break;
      }
      if (!error) return { usd, balance: Number(data?.total ?? 0), duplicate: !!data?.duplicate };
      logEvent("error", "credits_charge_failed", { user_id: userId, feature, ref, usd, attempt, code: error.code, msg: error.message });
      if (attempt === 0 && once) await new Promise((r) => setTimeout(r, 300));
    }
    return { usd, failed: true };
  } catch (e) {
    logEvent("error", "credits_charge_exception", { user_id: userId, feature, ref, usd, msg: String(e) });
    return { usd, failed: true };
  }
}

/** PostgREST "function not found" (migration not yet applied). */
export function isMissingFunction(error: { code?: string; message?: string }): boolean {
  return error.code === "PGRST202" || error.code === "42883" || /could not find the function/i.test(error.message ?? "");
}

/** Compact per-kind totals stored on the ledger row (for auditing costs). */
function summarize(items: ExtraSpend[]) {
  const m: Record<string, number> = {};
  const add = (k: string, v?: number) => { if (v) m[k] = (m[k] ?? 0) + v; };
  for (const it of items) {
    if (it.kind === "tokens") { add(`${it.model}:in`, it.inputTokens); add(`${it.model}:out`, it.outputTokens); }
    else if (it.kind === "tts") add(`tts:${it.model}:chars`, it.chars);
    else if (it.kind === "stt") add(`stt:${it.model}:sec`, it.seconds && Math.round(it.seconds * 10) / 10);
    else add(`image:${it.model}`, it.images ?? 1);
  }
  return m;
}

/** Gemini generateContent usage → spend item (for functions that call Gemini directly). */
export function geminiSpend(model: string, data: { usageMetadata?: Record<string, number> }): ExtraSpend[] {
  const u = data?.usageMetadata;
  if (!u) return [];
  return [{
    kind: "tokens", model,
    inputTokens: u.promptTokenCount ?? 0,
    outputTokens: (u.candidatesTokenCount ?? 0) + (u.thoughtsTokenCount ?? 0),
  }];
}
