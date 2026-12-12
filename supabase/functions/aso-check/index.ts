// Edge Function: aso-check — App Store search-position checks for Curion.
//
// The ONLY place that calls Apple's public iTunes Search API
// (https://itunes.apple.com/search?term=…&country=…&entity=software&limit=200).
// For each keyword × country it finds Curion by its exact App Store TRACK ID
// (from aso_config — never by name), stores the 1-based index in the returned
// results, or NOT_FOUND when Curion isn't in them. The value is the position in
// the API response at check time — a proxy, not a guaranteed live App Store rank.
//
// Callers (verify_jwt is off — this function authenticates every request itself):
//   • pg_cron (aso_cron.sql): header `x-aso-cron-secret` = the Vault secret,
//     body {"trigger":"schedule"}. Runs in the background (202 returned at once)
//     and checks only pairs with no successful result today, so the job can fire
//     several times a night and simply resume where the last call stopped.
//   • CortexAdmin manual refresh: the admin's Supabase JWT (user in public.admins),
//     body {"trigger":"manual","since":ISO,"keyword_id"?,"country_code"?}.
//     Synchronous, works for ≤ ~45 s, returns {processed, remaining}; the app
//     calls again with the same `since` until remaining = 0.
//
// Safety: a unique partial index on aso_runs allows only one 'running' run, so
// overlapping invocations get 409 instead of double-calling Apple. Requests are
// spaced (aso_config.request_interval_ms, default 3.1 s ≈ 19/min — under Apple's
// ~20/min guidance), retried with backoff on 429/403/5xx/network errors, and a
// run stops early if Apple keeps rate-limiting. Failures are logged on the run.
//
// SUPABASE_URL, SUPABASE_ANON_KEY and SUPABASE_SERVICE_ROLE_KEY are injected by
// Supabase automatically — no secrets to set.

import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

const ITUNES_SEARCH = "https://itunes.apple.com/search";
const SCHEDULE_BUDGET_MS = 115_000;  // background run (wall-clock limit is 150 s+)
const MANUAL_BUDGET_MS = 45_000;     // keep the admin's request short
const STALE_RUN_MS = 10 * 60_000;    // a 'running' row older than this is dead
const FETCH_TIMEOUT_MS = 15_000;
const BACKOFF_MS = [3_000, 8_000];   // waits before retry 1 and retry 2

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

type Pair = { keyword_id: string; keyword: string; country_code: string };
type Config = {
  app_track_id: number;
  results_limit: number;
  top_results_kept: number;
  request_interval_ms: number;
  max_daily_attempts: number;
};
type Competitor = { id: string; track_id: number; needsMeta: boolean };
type Outcome =
  | { kind: "ok"; results: Record<string, unknown>[] }
  | { kind: "error"; message: string; rateLimited: boolean };

declare const EdgeRuntime: { waitUntil(p: Promise<unknown>): void } | undefined;

// ---------------------------------------------------------------------------
// Apple
// ---------------------------------------------------------------------------
async function searchApple(term: string, country: string, limit: number): Promise<Outcome> {
  const url = `${ITUNES_SEARCH}?term=${encodeURIComponent(term)}&country=${country}` +
    `&entity=software&limit=${limit}`;
  let last = "unknown error";
  let rateLimited = false;
  for (let attempt = 0; attempt <= BACKOFF_MS.length; attempt++) {
    if (attempt > 0) await sleep(BACKOFF_MS[attempt - 1]);
    const ctrl = new AbortController();
    const timer = setTimeout(() => ctrl.abort(), FETCH_TIMEOUT_MS);
    try {
      const res = await fetch(url, { signal: ctrl.signal, headers: { "Accept": "application/json" } });
      const text = await res.text();
      if (res.status === 429 || res.status === 403) {
        rateLimited = true;
        last = `Apple returned HTTP ${res.status} (rate limited)`;
        continue;
      }
      if (res.status >= 500) { last = `Apple returned HTTP ${res.status}`; continue; }
      if (!res.ok) return { kind: "error", message: `Apple returned HTTP ${res.status}`, rateLimited: false };
      let body: { results?: unknown };
      try { body = JSON.parse(text); } catch { last = "Apple returned a non-JSON response"; continue; }
      if (!Array.isArray(body.results)) return { kind: "error", message: "Apple response had no results array", rateLimited: false };
      return { kind: "ok", results: body.results as Record<string, unknown>[] };
    } catch (e) {
      last = (e as Error)?.name === "AbortError" ? "Apple request timed out" : `Network error: ${(e as Error)?.message}`;
    } finally {
      clearTimeout(timer);
    }
  }
  return { kind: "error", message: last, rateLimited };
}

// 1-based index of a track ID in Apple's results, or null.
function positionOf(results: Record<string, unknown>[], trackId: number): number | null {
  const i = results.findIndex((r) => Number(r.trackId) === trackId);
  return i >= 0 ? i + 1 : null;
}

function compactTop(results: Record<string, unknown>[], n: number) {
  return results.slice(0, n).map((r, i) => ({
    p: i + 1,
    id: Number(r.trackId),
    name: r.trackName ?? null,
    developer: r.artistName ?? r.sellerName ?? null,
    icon: r.artworkUrl100 ?? r.artworkUrl60 ?? null,
    genre: r.primaryGenreName ?? null,
    rating: r.averageUserRating ?? null,
    ratings: r.userRatingCount ?? null,
    url: r.trackViewUrl ?? null,
  }));
}

// ---------------------------------------------------------------------------
// Run
// ---------------------------------------------------------------------------
async function beginRun(db: SupabaseClient, trigger: string, userId: string | null) {
  // Clear a dead lock (function crashed / hit its wall-clock limit mid-run).
  await db.from("aso_runs")
    .update({ status: "failed", finished_at: new Date().toISOString(), note: "Marked failed: run did not finish (stale lock)." })
    .eq("status", "running")
    .lt("started_at", new Date(Date.now() - STALE_RUN_MS).toISOString());

  const { data, error } = await db.from("aso_runs")
    .insert({ trigger, status: "running", requested_by: userId })
    .select("id").single();
  if (error) {
    if (error.code === "23505") return null;   // another run holds the lock
    throw new Error(`Couldn't start run: ${error.message}`);
  }
  return data.id as string;
}

async function runChecks(db: SupabaseClient, opts: {
  runId: string; pairs: Pair[]; cfg: Config; competitors: Competitor[]; budgetMs: number;
}) {
  const { runId, pairs, cfg, competitors, budgetMs } = opts;
  const started = Date.now();
  const stats = { attempted: 0, ranked: 0, notFound: 0, failed: 0 };
  const errors: { keyword: string; country: string; error: string; at: string }[] = [];
  let consecutiveRateLimits = 0;
  let stoppedReason: string | null = null;
  let processed = 0;
  let lastRequestAt = 0;
  // Competitor names/icons seen in results, to fill rows added by ID only.
  const seen = new Map<number, Record<string, unknown>>();

  for (const pair of pairs) {
    // Leave room for one more request incl. retries before the budget ends.
    if (Date.now() - started > budgetMs - (FETCH_TIMEOUT_MS + cfg.request_interval_ms)) {
      stoppedReason = "time budget reached — remaining pairs continue on the next call";
      break;
    }
    // Space request STARTS by request_interval_ms (Apple's response time counts).
    const wait = lastRequestAt + cfg.request_interval_ms - Date.now();
    if (processed > 0 && wait > 0) await sleep(wait);
    lastRequestAt = Date.now();

    const outcome = await searchApple(pair.keyword, pair.country_code, cfg.results_limit);
    stats.attempted++;
    processed++;

    let status: "RANKED" | "NOT_FOUND" | "ERROR";
    let position: number | null = null;
    let resultCount: number | null = null;
    let top: unknown[] = [];
    let errorText: string | null = null;
    let comp: { competitor_id: string; position: number | null }[] = [];

    if (outcome.kind === "ok") {
      consecutiveRateLimits = 0;
      resultCount = outcome.results.length;
      position = positionOf(outcome.results, cfg.app_track_id);
      status = position ? "RANKED" : "NOT_FOUND";
      top = compactTop(outcome.results, cfg.top_results_kept);
      comp = competitors.map((c) => {
        const pos = positionOf(outcome.results, c.track_id);
        if (pos && c.needsMeta && !seen.has(c.track_id)) seen.set(c.track_id, outcome.results[pos - 1]);
        return { competitor_id: c.id, position: pos };
      });
      if (status === "RANKED") stats.ranked++; else stats.notFound++;
    } else {
      status = "ERROR";
      errorText = outcome.message;
      stats.failed++;
      errors.push({ keyword: pair.keyword, country: pair.country_code, error: outcome.message, at: new Date().toISOString() });
      consecutiveRateLimits = outcome.rateLimited ? consecutiveRateLimits + 1 : 0;
    }

    const { error: recErr } = await db.rpc("aso_record_check", {
      p_run: runId, p_keyword: pair.keyword_id, p_country: pair.country_code,
      p_status: status, p_position: position, p_result_count: resultCount,
      p_top: top, p_error: errorText, p_competitors: comp,
    });
    if (recErr) {
      errors.push({ keyword: pair.keyword, country: pair.country_code, error: `DB write failed: ${recErr.message}`, at: new Date().toISOString() });
      console.error("aso_record_check failed", recErr);
    }

    if (consecutiveRateLimits >= 2) {
      stoppedReason = "Apple is rate-limiting — stopped early; remaining pairs retry later";
      break;
    }
  }

  for (const [trackId, r] of seen) {
    await db.from("aso_competitors").update({
      name: r.trackName ?? null,
      developer: r.artistName ?? r.sellerName ?? null,
      artwork_url: r.artworkUrl100 ?? r.artworkUrl60 ?? null,
      store_url: r.trackViewUrl ?? null,
    }).eq("track_id", trackId).is("name", null);
  }

  return { stats, errors, processed, stoppedReason };
}

async function finishRun(db: SupabaseClient, runId: string, r: Awaited<ReturnType<typeof runChecks>>,
                         remaining: number, crash?: string) {
  const status = crash ? "failed"
    : r.stats.failed > 0 || r.stoppedReason?.startsWith("Apple") ? (r.stats.ranked + r.stats.notFound > 0 ? "partial" : "failed")
    : "succeeded";
  await db.from("aso_runs").update({
    status,
    finished_at: new Date().toISOString(),
    checks_attempted: r.stats.attempted,
    checks_ranked: r.stats.ranked,
    checks_not_found: r.stats.notFound,
    checks_failed: r.stats.failed,
    remaining,
    errors: r.errors.slice(0, 200),
    note: crash ?? r.stoppedReason,
  }).eq("id", runId);
  return status;
}

// ---------------------------------------------------------------------------
// HTTP entry
// ---------------------------------------------------------------------------
Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL")!;
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY")!;
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
  const db = createClient(url, serviceKey, { auth: { persistSession: false } });

  let body: Record<string, unknown> = {};
  try { body = await req.json(); } catch { /* empty body is fine */ }
  const trigger = body.trigger === "schedule" ? "schedule" : "manual";

  // ---- Authenticate ------------------------------------------------------
  let userId: string | null = null;
  if (trigger === "schedule") {
    const secret = req.headers.get("x-aso-cron-secret") ?? "";
    const { data: ok } = await db.rpc("aso_verify_cron_secret", { p_secret: secret });
    if (ok !== true) return json({ error: "Unauthorized" }, 401);
  } else {
    const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    const { data: u } = await createClient(url, anonKey).auth.getUser(token);
    userId = u?.user?.id ?? null;
    if (!userId) return json({ error: "Please sign in as an admin." }, 401);
    const { data: adm } = await db.from("admins").select("id").eq("id", userId).maybeSingle();
    if (!adm) return json({ error: "Admins only." }, 403);
  }

  // ---- Load config + work list ------------------------------------------
  const { data: cfg, error: cfgErr } = await db.from("aso_config")
    .select("app_track_id,results_limit,top_results_kept,request_interval_ms,max_daily_attempts")
    .eq("id", true).single();
  if (cfgErr || !cfg) return json({ error: "aso_config missing — run supabase/aso.sql" }, 500);

  let since: string | null = null;
  if (trigger === "manual") {
    const s = typeof body.since === "string" ? Date.parse(body.since) : NaN;
    // Default: this call is the start of the refresh. Never accept a future time.
    since = new Date(Number.isFinite(s) ? Math.min(s, Date.now()) : Date.now()).toISOString();
  }
  const keywordId = typeof body.keyword_id === "string" ? body.keyword_id : null;
  const countryCode = typeof body.country_code === "string" ? body.country_code.toLowerCase() : null;

  const { data: pairs, error: pErr } = await db.rpc("aso_pending_checks", {
    p_since: since, p_keyword: keywordId, p_country: countryCode,
    p_max_attempts: (cfg as Config).max_daily_attempts,
  });
  if (pErr) return json({ error: `Couldn't load keywords: ${pErr.message}` }, 500);
  const work = (pairs ?? []) as Pair[];

  // Nothing to do → no Apple calls, no run row (keeps the log clean).
  if (work.length === 0) return json({ processed: 0, remaining: 0, status: "up_to_date", since });

  const { data: comps } = await db.from("aso_competitors").select("id,track_id,name");
  const competitors: Competitor[] = ((comps ?? []) as { id: string; track_id: number; name: string | null }[])
    .map((c) => ({ id: c.id, track_id: Number(c.track_id), needsMeta: !c.name }));

  // ---- Lock ---------------------------------------------------------------
  let runId: string | null;
  try { runId = await beginRun(db, trigger, userId); }
  catch (e) { return json({ error: (e as Error).message }, 500); }
  if (!runId) return json({ error: "Another ranking check is already running. Try again in a few minutes.", status: "busy" }, 409);

  const budgetMs = trigger === "schedule" ? SCHEDULE_BUDGET_MS : MANUAL_BUDGET_MS;
  const job = (async () => {
    try {
      const r = await runChecks(db, { runId: runId!, pairs: work, cfg: cfg as Config, competitors, budgetMs });
      const remaining = Math.max(0, work.length - r.processed);
      const status = await finishRun(db, runId!, r, remaining);
      return { run_id: runId, status, processed: r.processed, remaining, ...r.stats, note: r.stoppedReason, errors: r.errors, since };
    } catch (e) {
      console.error("aso-check crashed", e);
      const empty = { stats: { attempted: 0, ranked: 0, notFound: 0, failed: 0 }, errors: [], processed: 0, stoppedReason: null };
      await finishRun(db, runId!, empty, work.length, `Crashed: ${(e as Error)?.message}`);
      throw e;
    }
  })();

  if (trigger === "schedule" && typeof EdgeRuntime !== "undefined") {
    EdgeRuntime.waitUntil(job.catch(() => {}));
    return json({ accepted: true, run_id: runId, pending: work.length }, 202);
  }
  try { return json(await job); }
  catch (e) { return json({ error: (e as Error)?.message ?? "Check failed" }, 500); }
});
