# ASO Intelligence — App Store search-position tracker

Internal, admin-only. Tracks where **Curion** appears in Apple's public iTunes
Search API results for a set of keywords × countries, once a day, and keeps the
history. It lives in the **CortexAdmin** app (Admin Console ▸ **ASO Intelligence**).
The player app is untouched.

> **What the numbers mean.** "Position" is the 1-based index of Curion's App
> Store **track ID** (`6784620799`) in the response of
> `https://itunes.apple.com/search?term=…&country=…&entity=software&limit=200`
> at the time of the check. It is a useful proxy, **not** a guaranteed live
> organic App Store ranking (the store personalises and changes results). If
> Curion isn't in the 200 results the check is stored as **NOT_FOUND**, never as
> a guessed rank. Apple publishes no search-volume or popularity data, so none is
> stored or shown.

## Architecture

```
CortexAdmin (SwiftUI, admin JWT)                 pg_cron  (02:00–05:50 UTC, every 10 min)
   │  REST: aso_* tables & views (RLS: admins)        │  x-aso-cron-secret (from Vault)
   │  POST functions/v1/aso-check  (manual refresh)   │
   └──────────────────────────────┐   ┌───────────────┘
                                  ▼   ▼
                     Edge Function  aso-check  (service role, server-side only)
                                  │  ~19 req/min, retries, backoff, run lock
                                  ▼
                 https://itunes.apple.com/search  (entity=software, limit=200)
                                  │
                                  ▼
          aso_rankings (1 row / keyword × country × UTC day) + aso_competitor_rankings
```

| Piece | File |
|---|---|
| Schema, RLS, views, helper functions, seed data | [`aso.sql`](aso.sql) |
| Daily schedule | [`aso_cron.sql`](aso_cron.sql) |
| Backend (the only code that calls Apple) | [`functions/aso-check/index.ts`](functions/aso-check/index.ts) |
| Admin UI | [`../CortexAdmin/ASO/`](../CortexAdmin/ASO/) |

Reused from the existing app: the `admins` table and its RLS pattern, the
admin sign-in + token refresh in `SupabaseService.send` (now `internal` so the
admin target can call it — no behaviour change), the `CX` design tokens and
`CXCard`, and the pg_cron + pg_net + Vault setup already used by `keepwarm.sql`.

## Data model

| Table / view | Purpose |
|---|---|
| `aso_config` | Single row: Curion's track ID, results limit (200), top-N apps kept per check (25), request spacing (3.1 s), max attempts per pair per day (3). |
| `aso_countries` | Storefronts (`us gb in au ca` seeded). Add any ISO alpha-2 code; pause with `enabled`. |
| `aso_categories` | The 8 starter categories; editable. |
| `aso_keywords` + `aso_keyword_countries` | Keywords, category, on/off, notes, `last_checked_at`, and which countries each is tracked in. |
| `aso_rankings` | One row per keyword × country × **UTC day** (unique constraint → no duplicates). `status` RANKED / NOT_FOUND / ERROR, `position`, `result_count`, the top 25 apps returned (`top_results`), `checked_at`, `attempts`, `run_id`. |
| `aso_competitors` / `aso_competitor_rankings` | Tracked competitor apps (by track ID) and their position on every check. |
| `aso_runs` | One row per invocation that did work: trigger, status, counts, errors, note. A unique partial index allows only one `running` row → no duplicate executions. |
| `aso_keyword_stats` (view) | Current, previous, ~7-day-ago, ~30-day-ago and best position per keyword × country, plus the latest attempt's error. |
| `aso_latest_rankings`, `aso_competitor_latest`, `aso_discovered_apps` (views) | Latest successful check per pair; tracked competitors vs Curion; apps that appear most often in the stored top results. |

All views are `security_invoker`, so they obey the same RLS as the tables.

## Security

- RLS is on for every `aso_*` table: only users in `public.admins` can read or
  write. `anon` has no grants. Verified: anon → permission denied; signed-in
  non-admin → 0 rows.
- `aso-check` authenticates every request itself (deployed with
  `--no-verify-jwt`): either the pg_cron shared secret, or an admin's JWT checked
  against `public.admins`. Anything else gets 401/403.
- The cron secret is generated **inside Supabase Vault** by `aso.sql` and read by
  the cron job at run time — it is never written to a file or shown in the app.
- The service-role key is only ever the one Supabase injects into the function.
- `aso_pending_checks`, `aso_record_check` and `aso_verify_cron_secret` are
  `SECURITY DEFINER` with `search_path = ''` and are executable **only** by
  `service_role`.

## How a check works

1. The function loads `aso_config` and asks `aso_pending_checks` for the work:
   - **Scheduled:** pairs with no successful result today (and < 3 attempts).
     Once everything is collected, later calls return `up_to_date` **without
     calling Apple** and without writing a run row.
   - **Manual:** pairs not attempted since the refresh started (`since`), so the
     app can call repeatedly until `remaining = 0`.
2. It takes the run lock (insert into `aso_runs`; a second concurrent call gets
   **409**). Locks older than 10 minutes are treated as dead and released.
3. For each pair it calls Apple, spacing request starts 3.1 s apart (~19/min).
   429/403/5xx/timeouts are retried twice with 3 s / 8 s backoff; two pairs in a
   row rate-limited stops the run early (the rest resume on the next call).
4. Position = index of `trackId == aso_config.app_track_id`; competitor positions
   are found the same way. `aso_record_check` stores everything atomically. **A
   failed attempt never overwrites a good result already collected that day.**
5. Scheduled runs work for ≤ 115 s in the background (202 returned immediately);
   manual calls work for ≤ 45 s and return `{processed, remaining, …}`.

Capacity: ~35 checks per call × 24 calls per night ≈ 800 keyword × country pairs.
To track more, widen the hours in `aso_cron.sql` (e.g. `*/10 1-7 * * *`).

## Setup (already done on project `lrzvmzkrtwawpiqxrkik`)

```bash
# 1. Database (SQL editor, or MCP/CLI) — idempotent
#    run supabase/aso.sql
# 2. Function
supabase functions deploy aso-check --no-verify-jwt --project-ref lrzvmzkrtwawpiqxrkik
# 3. Schedule — run supabase/aso_cron.sql in the SQL editor
```

Then open CortexAdmin ▸ Admin Console ▸ **ASO Intelligence** (signed in under
Cloud sync as an admin).

## Using it

- **Overview** — keywords tracked, keywords ranking, keywords not in the top 200,
  countries monitored, improving / declining since the previous check, where
  Curion performs best (by country), biggest movers, last run.
- **Rankings** — searchable table with country, category and sort filters; current,
  previous, change, last checked. Swipe a row to check it now.
- **Keyword detail** — position chart (30 d / 90 d / 1 y, per country, NOT_FOUND
  shown as ✕ at #200), country comparison (previous, vs 7 days, vs 30 days, best),
  the top 25 apps Apple returned alongside Curion (tap **Track** to follow one),
  and the raw history.
- **Competitors** — tracked apps with countries/keywords they appear in and
  head-to-head vs Curion; "Frequently in the same results" to discover new ones;
  add by App Store ID or link.
- **Manage** — add/edit/delete keywords, assign categories and countries, turn
  tracking on/off, manage categories and countries, view the run log.
- **Refresh** (toolbar) — checks everything now via the backend; also per keyword
  or per keyword × country from swipe actions.

Change semantics: "previous" is the previous **successful** check (ERROR rows are
ignored). Up = a smaller position number. *Entered* = NOT_FOUND → ranked;
*Dropped* = ranked → NOT_FOUND.

## Operations

```sql
select * from public.aso_runs order by started_at desc limit 20;            -- run log
select * from cron.job where jobname = 'aso-daily-check';                   -- schedule
select * from public.aso_keyword_stats where current_status is null;        -- never checked
update public.aso_config set request_interval_ms = 4000;                    -- slow down
select cron.unschedule('aso-daily-check');                                  -- pause schedule
```

Function logs: Supabase dashboard ▸ Edge Functions ▸ `aso-check` ▸ Logs.

## Verified on 2026-12-06

- Live end-to-end run: 40 pairs (8 keywords × 5 countries) collected over two
  scheduled calls, 0 errors, 1 row per pair. "clinical simulator" (US) = #4,
  matching a direct API call; "medical student" (US) = NOT_FOUND, also matching.
- Two simultaneous scheduled calls → one 202, one 409 (lock works).
- Re-running after collection → 0 pending, no Apple requests.
- Simulated failure after a success → existing result kept (`kept`).
- RLS: anon denied; non-admin sees 0 rows and cannot call helper functions.
- Competitor added by ID only → name/icon filled from Apple's results.
- `CortexAdmin` and `Cortex` (player) both build cleanly.

Not yet verified by hand: the admin UI screens against a live admin login (needs
the admin's password) and the manual-refresh path end to end from the app.
