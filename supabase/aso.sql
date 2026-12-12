-- ============================================================================
-- ASO Intelligence — App Store search-position tracker (internal, admin-only)
-- ============================================================================
-- Tracks where Curion appears in Apple's public iTunes Search API results
-- (https://itunes.apple.com/search, entity=software, limit=200) for a set of
-- keywords × countries, once a day, and keeps the history.
--
-- IMPORTANT: the stored "position" is the index of Curion's track ID in the
-- iTunes Search API response at the time of the check. It is a useful proxy,
-- NOT a guaranteed live organic App Store ranking, and Apple publishes no
-- search-volume / popularity numbers — none are stored or invented here.
--
-- Everything here is additive (new aso_* objects only). Nothing existing is
-- altered. Idempotent: safe to re-run in the SQL editor.
--
-- Security: every table has RLS on, and only users listed in public.admins can
-- read or write. The edge function `aso-check` uses the service role (injected
-- by Supabase, never shipped). The pg_cron → function shared secret is created
-- inside Supabase Vault by this script, so it never appears in any file.
--
-- Run order: this file, then deploy `functions/aso-check`, then aso_cron.sql.
-- ============================================================================

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------------------
-- Config (single row) — the app identity is a TRACK ID, never a name.
-- ---------------------------------------------------------------------------
create table if not exists public.aso_config (
  id                   boolean primary key default true check (id),
  app_track_id         bigint  not null,
  app_name             text    not null default 'Curion',
  results_limit        int     not null default 200 check (results_limit between 1 and 200),
  top_results_kept     int     not null default 25  check (top_results_kept between 0 and 200),
  request_interval_ms  int     not null default 3100 check (request_interval_ms >= 1000),
  max_daily_attempts   int     not null default 3   check (max_daily_attempts between 1 and 10),
  updated_at           timestamptz not null default now()
);
-- Curion on the App Store: https://apps.apple.com/app/id6784620799
insert into public.aso_config (id, app_track_id, app_name)
values (true, 6784620799, 'Curion')
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- Countries (extensible: add a row with an ISO 3166-1 alpha-2 code)
-- ---------------------------------------------------------------------------
create table if not exists public.aso_countries (
  code        text primary key check (code ~ '^[a-z]{2}$'),
  name        text not null,
  enabled     boolean not null default true,
  sort_order  int not null default 100,
  created_at  timestamptz not null default now()
);
insert into public.aso_countries (code, name, sort_order) values
  ('us', 'United States', 10),
  ('gb', 'United Kingdom', 20),
  ('in', 'India', 30),
  ('au', 'Australia', 40),
  ('ca', 'Canada', 50)
on conflict (code) do nothing;

-- ---------------------------------------------------------------------------
-- Keyword categories
-- ---------------------------------------------------------------------------
create table if not exists public.aso_categories (
  id          uuid primary key default gen_random_uuid(),
  name        text not null unique check (length(btrim(name)) between 1 and 60),
  sort_order  int not null default 100,
  created_at  timestamptz not null default now()
);
insert into public.aso_categories (name, sort_order) values
  ('Clinical Simulation', 10),
  ('Medical Education', 20),
  ('Clinical Cases', 30),
  ('Clinical Reasoning', 40),
  ('Medical Students', 50),
  ('History Taking', 60),
  ('Medical Examination', 70),
  ('Diagnostic Skills', 80)
on conflict (name) do nothing;

-- ---------------------------------------------------------------------------
-- Keywords + the countries each one is tracked in
-- ---------------------------------------------------------------------------
create table if not exists public.aso_keywords (
  id               uuid primary key default gen_random_uuid(),
  keyword          text not null check (length(btrim(keyword)) between 1 and 100),
  category_id      uuid references public.aso_categories(id) on delete set null,
  enabled          boolean not null default true,
  notes            text,
  last_checked_at  timestamptz,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create unique index if not exists aso_keywords_keyword_uq on public.aso_keywords (lower(btrim(keyword)));
create index if not exists aso_keywords_category_idx on public.aso_keywords (category_id);

create table if not exists public.aso_keyword_countries (
  keyword_id    uuid not null references public.aso_keywords(id) on delete cascade,
  country_code  text not null references public.aso_countries(code) on update cascade on delete cascade,
  primary key (keyword_id, country_code)
);
create index if not exists aso_keyword_countries_country_idx on public.aso_keyword_countries (country_code);

create or replace function public.aso_touch_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;

drop trigger if exists aso_keywords_touch on public.aso_keywords;
create trigger aso_keywords_touch before update on public.aso_keywords
  for each row execute function public.aso_touch_updated_at();

-- ---------------------------------------------------------------------------
-- Competitors (tracked by App Store track ID)
-- ---------------------------------------------------------------------------
create table if not exists public.aso_competitors (
  id           uuid primary key default gen_random_uuid(),
  track_id     bigint not null unique check (track_id > 0),
  name         text,
  developer    text,
  artwork_url  text,
  store_url    text,
  notes        text,
  created_at   timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Runs (one row per function invocation that did work) — logs + the lock
-- ---------------------------------------------------------------------------
create table if not exists public.aso_runs (
  id                uuid primary key default gen_random_uuid(),
  trigger           text not null check (trigger in ('schedule', 'manual')),
  status            text not null default 'running'
                    check (status in ('running', 'succeeded', 'partial', 'failed')),
  requested_by      uuid,
  started_at        timestamptz not null default now(),
  finished_at       timestamptz,
  checks_attempted  int not null default 0,
  checks_ranked     int not null default 0,
  checks_not_found  int not null default 0,
  checks_failed     int not null default 0,
  remaining         int,
  errors            jsonb not null default '[]'::jsonb,
  note              text
);
-- At most ONE run may be 'running' at a time → prevents duplicate executions.
create unique index if not exists aso_runs_single_running on public.aso_runs ((true)) where status = 'running';
create index if not exists aso_runs_started_idx on public.aso_runs (started_at desc);

-- ---------------------------------------------------------------------------
-- Rankings — one row per keyword × country × collection day (UTC)
-- ---------------------------------------------------------------------------
create table if not exists public.aso_rankings (
  id               uuid primary key default gen_random_uuid(),
  keyword_id       uuid not null references public.aso_keywords(id) on delete cascade,
  country_code     text not null references public.aso_countries(code) on update cascade on delete cascade,
  collected_on     date not null,
  checked_at       timestamptz not null default now(),   -- time of the stored result
  last_attempt_at  timestamptz not null default now(),   -- time of the latest attempt (incl. failures)
  status           text not null check (status in ('RANKED', 'NOT_FOUND', 'ERROR')),
  position         int check (position between 1 and 200),
  result_count     int,
  top_results      jsonb not null default '[]'::jsonb,   -- first N apps Apple returned (for competitor discovery)
  error            text,
  attempts         int not null default 1,
  run_id           uuid references public.aso_runs(id) on delete set null,
  constraint aso_rankings_position_matches_status check ((status = 'RANKED') = (position is not null)),
  constraint aso_rankings_one_per_day unique (keyword_id, country_code, collected_on)
);
create index if not exists aso_rankings_pair_day_idx on public.aso_rankings (keyword_id, country_code, collected_on desc);
create index if not exists aso_rankings_day_idx on public.aso_rankings (collected_on);
create index if not exists aso_rankings_run_idx on public.aso_rankings (run_id);
create index if not exists aso_rankings_country_idx on public.aso_rankings (country_code);

create table if not exists public.aso_competitor_rankings (
  ranking_id     uuid not null references public.aso_rankings(id) on delete cascade,
  competitor_id  uuid not null references public.aso_competitors(id) on delete cascade,
  position       int check (position between 1 and 200),  -- NULL = not in the returned results
  primary key (ranking_id, competitor_id)
);
create index if not exists aso_competitor_rankings_comp_idx on public.aso_competitor_rankings (competitor_id);

-- ---------------------------------------------------------------------------
-- Row Level Security — admins only. No anon / player access at all.
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['aso_config','aso_countries','aso_categories','aso_keywords',
                           'aso_keyword_countries','aso_competitors','aso_runs',
                           'aso_rankings','aso_competitor_rankings']
  loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists "aso admins all" on public.%I', t);
    execute format($p$create policy "aso admins all" on public.%I for all to authenticated
                     using (exists (select 1 from public.admins a where a.id = (select auth.uid())))
                     with check (exists (select 1 from public.admins a where a.id = (select auth.uid())))$p$, t);
    execute format('revoke all on public.%I from anon', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Read models (security_invoker → the caller's RLS applies, i.e. admins only)
-- ---------------------------------------------------------------------------

-- Per keyword × country: current, previous, ~7-day-ago, ~30-day-ago, best.
-- "Successful" checks are RANKED or NOT_FOUND; ERROR rows never count as data.
create or replace view public.aso_keyword_stats with (security_invoker = true) as
select
  k.id                 as keyword_id,
  k.keyword,
  k.enabled,
  k.category_id,
  cat.name             as category_name,
  kc.country_code,
  co.name              as country_name,
  co.enabled           as country_enabled,
  k.last_checked_at,
  cur.status           as current_status,
  cur.position         as current_position,
  cur.collected_on     as current_collected_on,
  cur.checked_at       as current_checked_at,
  cur.result_count     as current_result_count,
  prev.status          as previous_status,
  prev.position        as previous_position,
  prev.collected_on    as previous_collected_on,
  wk.status            as week_status,
  wk.position          as week_position,
  wk.collected_on      as week_collected_on,
  mo.status            as month_status,
  mo.position          as month_position,
  mo.collected_on      as month_collected_on,
  best.position        as best_position,
  best.collected_on    as best_collected_on,
  latest.status        as latest_attempt_status,
  latest.error         as latest_error,
  latest.last_attempt_at as latest_attempt_at
from public.aso_keywords k
join public.aso_keyword_countries kc on kc.keyword_id = k.id
join public.aso_countries co on co.code = kc.country_code
left join public.aso_categories cat on cat.id = k.category_id
left join lateral (
  select r.status, r.position, r.collected_on, r.checked_at, r.result_count
  from public.aso_rankings r
  where r.keyword_id = k.id and r.country_code = kc.country_code and r.status <> 'ERROR'
  order by r.collected_on desc limit 1
) cur on true
left join lateral (
  select r.status, r.position, r.collected_on
  from public.aso_rankings r
  where r.keyword_id = k.id and r.country_code = kc.country_code and r.status <> 'ERROR'
  order by r.collected_on desc offset 1 limit 1
) prev on true
left join lateral (
  select r.status, r.position, r.collected_on
  from public.aso_rankings r
  where r.keyword_id = k.id and r.country_code = kc.country_code and r.status <> 'ERROR'
    and r.collected_on <= cur.collected_on - 7
  order by r.collected_on desc limit 1
) wk on true
left join lateral (
  select r.status, r.position, r.collected_on
  from public.aso_rankings r
  where r.keyword_id = k.id and r.country_code = kc.country_code and r.status <> 'ERROR'
    and r.collected_on <= cur.collected_on - 30
  order by r.collected_on desc limit 1
) mo on true
left join lateral (
  select r.position, r.collected_on
  from public.aso_rankings r
  where r.keyword_id = k.id and r.country_code = kc.country_code and r.status = 'RANKED'
  order by r.position asc, r.collected_on desc limit 1
) best on true
left join lateral (
  select r.status, r.error, r.last_attempt_at
  from public.aso_rankings r
  where r.keyword_id = k.id and r.country_code = kc.country_code
  order by r.collected_on desc limit 1
) latest on true;

-- Latest successful check per keyword × country.
create or replace view public.aso_latest_rankings with (security_invoker = true) as
select distinct on (r.keyword_id, r.country_code)
  r.id, r.keyword_id, r.country_code, r.collected_on, r.checked_at,
  r.status, r.position, r.result_count, r.top_results
from public.aso_rankings r
where r.status <> 'ERROR'
order by r.keyword_id, r.country_code, r.collected_on desc;

-- Tracked competitors vs Curion on each pair's latest successful check.
create or replace view public.aso_competitor_latest with (security_invoker = true) as
select
  c.id            as competitor_id,
  c.track_id,
  c.name          as competitor_name,
  c.developer,
  l.keyword_id,
  k.keyword,
  l.country_code,
  l.collected_on,
  cr.position     as competitor_position,
  l.status        as curion_status,
  l.position      as curion_position
from public.aso_latest_rankings l
join public.aso_competitor_rankings cr on cr.ranking_id = l.id
join public.aso_competitors c on c.id = cr.competitor_id
join public.aso_keywords k on k.id = l.keyword_id;

-- Apps that appear in the stored top-N of the latest checks (discovery list).
create or replace view public.aso_discovered_apps with (security_invoker = true) as
with cfg as (select app_track_id from public.aso_config where id),
apps as (
  select (e->>'id')::bigint as track_id, e->>'name' as name, e->>'developer' as developer,
         e->>'icon' as icon, (e->>'p')::int as position, l.keyword_id, l.country_code
  from public.aso_latest_rankings l
  cross join lateral jsonb_array_elements(l.top_results) e
)
select a.track_id,
       max(a.name)       as name,
       max(a.developer)  as developer,
       max(a.icon)       as icon,
       count(*)          as appearances,
       count(distinct a.keyword_id) as keyword_count,
       array_agg(distinct a.country_code order by a.country_code) as countries,
       min(a.position)   as best_position,
       round(avg(a.position)::numeric, 1) as avg_position,
       exists (select 1 from public.aso_competitors c where c.track_id = a.track_id) as is_tracked
from apps a
where a.track_id is distinct from (select app_track_id from cfg)
group by a.track_id;

revoke all on public.aso_keyword_stats, public.aso_latest_rankings,
              public.aso_competitor_latest, public.aso_discovered_apps from anon;

-- ---------------------------------------------------------------------------
-- Service-role-only helpers used by the aso-check edge function
-- ---------------------------------------------------------------------------

-- Keyword × country pairs that still need checking.
--   p_since NULL (scheduled run): pairs with no successful result today and
--     fewer than p_max_attempts attempts today.
--   p_since set (manual refresh): pairs not attempted since p_since, so a manual
--     refresh can be continued across several calls without repeating work.
create or replace function public.aso_pending_checks(
  p_since        timestamptz default null,
  p_keyword      uuid default null,
  p_country      text default null,
  p_max_attempts int default 3
) returns table (keyword_id uuid, keyword text, country_code text)
language sql stable security definer set search_path = '' as $$
  select k.id, btrim(k.keyword), kc.country_code
  from public.aso_keywords k
  join public.aso_keyword_countries kc on kc.keyword_id = k.id
  join public.aso_countries co on co.code = kc.country_code
  left join public.aso_rankings r
         on r.keyword_id = k.id and r.country_code = kc.country_code
        and r.collected_on = (now() at time zone 'utc')::date
  where (k.enabled or p_keyword is not null)
    and (co.enabled or p_country is not null)
    and (p_keyword is null or k.id = p_keyword)
    and (p_country is null or kc.country_code = p_country)
    and case
          when p_since is null then r.id is null or (r.status = 'ERROR' and r.attempts < p_max_attempts)
          else r.id is null or r.last_attempt_at < p_since
        end
  order by k.last_checked_at nulls first, k.keyword, co.sort_order;
$$;

-- Store one check atomically: ranking row (upsert per day), tracked-competitor
-- positions, and the keyword's last_checked_at. A failed attempt never
-- overwrites a good result already collected for the same day.
create or replace function public.aso_record_check(
  p_run          uuid,
  p_keyword      uuid,
  p_country      text,
  p_status       text,
  p_position     int,
  p_result_count int,
  p_top          jsonb,
  p_error        text,
  p_competitors  jsonb
) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_id    uuid;
  v_today date := (now() at time zone 'utc')::date;
begin
  if p_status not in ('RANKED', 'NOT_FOUND', 'ERROR') then
    raise exception 'bad status %', p_status;
  end if;

  insert into public.aso_rankings as r
    (keyword_id, country_code, collected_on, checked_at, last_attempt_at, status, position,
     result_count, top_results, error, run_id)
  values
    (p_keyword, p_country, v_today, now(), now(), p_status,
     case when p_status = 'RANKED' then p_position end,
     p_result_count, coalesce(p_top, '[]'::jsonb), p_error, p_run)
  on conflict (keyword_id, country_code, collected_on) do update set
     checked_at      = excluded.checked_at,
     last_attempt_at = excluded.last_attempt_at,
     status          = excluded.status,
     position        = excluded.position,
     result_count    = excluded.result_count,
     top_results     = excluded.top_results,
     error           = excluded.error,
     run_id          = excluded.run_id,
     attempts        = r.attempts + 1
  where excluded.status <> 'ERROR' or r.status = 'ERROR'
  returning r.id into v_id;

  if v_id is null then
    -- Failed attempt on a day that already has good data: keep the data.
    update public.aso_rankings
       set attempts = attempts + 1, last_attempt_at = now()
     where keyword_id = p_keyword and country_code = p_country and collected_on = v_today;
    return 'kept';
  end if;

  if p_status <> 'ERROR' then
    delete from public.aso_competitor_rankings where ranking_id = v_id;
    insert into public.aso_competitor_rankings (ranking_id, competitor_id, position)
    select v_id, (e->>'competitor_id')::uuid, nullif(e->>'position', '')::int
    from jsonb_array_elements(coalesce(p_competitors, '[]'::jsonb)) e
    on conflict do nothing;
    update public.aso_keywords set last_checked_at = now() where id = p_keyword;
  end if;
  return 'stored';
end $$;

-- pg_cron → edge function shared secret, generated inside Vault (never in a file).
do $$
begin
  if not exists (select 1 from vault.secrets where name = 'aso_cron_secret') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'),
                                'aso_cron_secret',
                                'Shared secret: pg_cron job aso-daily-check -> aso-check edge function');
  end if;
end $$;

create or replace function public.aso_verify_cron_secret(p_secret text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(length(p_secret) > 0, false) and exists (
    select 1 from vault.decrypted_secrets
    where name = 'aso_cron_secret' and decrypted_secret = p_secret);
$$;

revoke all on function public.aso_pending_checks(timestamptz, uuid, text, int) from public, anon, authenticated;
revoke all on function public.aso_record_check(uuid, uuid, text, text, int, int, jsonb, text, jsonb) from public, anon, authenticated;
revoke all on function public.aso_verify_cron_secret(text) from public, anon, authenticated;
grant execute on function public.aso_pending_checks(timestamptz, uuid, text, int) to service_role;
grant execute on function public.aso_record_check(uuid, uuid, text, text, int, int, jsonb, text, jsonb) to service_role;
grant execute on function public.aso_verify_cron_secret(text) to service_role;
revoke all on function public.aso_touch_updated_at() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Starter keywords (one per category, all five countries). Edit freely in the
-- admin app — these are only a seed and are skipped if they already exist.
-- ---------------------------------------------------------------------------
with seed(keyword, category) as (values
  ('clinical simulator',      'Clinical Simulation'),
  ('medical education',       'Medical Education'),
  ('clinical cases',          'Clinical Cases'),
  ('clinical reasoning',      'Clinical Reasoning'),
  ('medical student',         'Medical Students'),
  ('history taking',          'History Taking'),
  ('medical examination',     'Medical Examination'),
  ('diagnosis game',          'Diagnostic Skills')
), ins as (
  insert into public.aso_keywords (keyword, category_id)
  select s.keyword, c.id from seed s join public.aso_categories c on c.name = s.category
  on conflict do nothing
  returning id
)
insert into public.aso_keyword_countries (keyword_id, country_code)
select ins.id, co.code from ins cross join public.aso_countries co
on conflict do nothing;
