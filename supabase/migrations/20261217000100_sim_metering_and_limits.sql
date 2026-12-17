-- =============================================================================
-- 20261217000100 — Simulator metering, rate limits, request de-duplication
-- STATUS: PREPARED, NOT APPLIED. Apply only after review (see docs/production-readiness/MIGRATIONS.md).
--
-- What this changes (additive only — no existing row is modified or deleted):
--   • NEW table  public.ai_limit_config      — tunable limits (no redeploy needed)
--   • NEW table  public.ai_rate_counters     — per-user / global request counters
--   • NEW table  public.sim_requests         — request_id de-duplication for sim turns
--   • NEW index  credit_ledger_charge_ref_once — one charge per request-scoped ref
--                (partial: only the new request-scoped refs, which contain ':')
--   • NEW functions (service_role only): sim_request_guard, credits_charge_once,
--                sim_request_claim, sim_request_finish, _ai_limit
-- Existing credits_charge / credits_gate / pricing are NOT changed.
-- Rollback: see the DOWN block at the end of this file.
-- =============================================================================

-- ---- Tunable limits ---------------------------------------------------------
create table if not exists public.ai_limit_config (
  key        text primary key,
  value      numeric not null,
  note       text,
  updated_at timestamptz not null default now()
);
alter table public.ai_limit_config enable row level security;   -- no policies: service role only

insert into public.ai_limit_config (key, value, note) values
  ('sim_requests_per_minute',    40,    'AI-using simulator requests per user per minute (turn + voice)'),
  ('sim_requests_per_day',       1500,  'AI-using simulator requests per user per UTC day'),
  ('global_ai_requests_per_day', 50000, 'All users combined per UTC day (cost circuit breaker)'),
  ('in_case_overdraft_credits',  100,   'Max unpaid credits a 0-balance user may run up inside one encounter'),
  ('ai_kill_switch',             0,     '1 = refuse every new AI simulator request (emergency stop)')
on conflict (key) do nothing;

create or replace function public._ai_limit(p_key text, p_default numeric)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce((select value from public.ai_limit_config where key = p_key), p_default);
$$;

-- ---- Counters ---------------------------------------------------------------
create table if not exists public.ai_rate_counters (
  scope        text        not null,          -- 'sim:u:<uid>:m' | 'sim:u:<uid>:d' | 'ai:global:d'
  window_start timestamptz not null,
  count        integer     not null default 0,
  primary key (scope, window_start)
);
create index if not exists ai_rate_counters_window_idx on public.ai_rate_counters (window_start);
alter table public.ai_rate_counters enable row level security;  -- service role only

-- One call per simulator request. Returns {allowed:true} or
-- {allowed:false, error:'rate_limited'|'insufficient_credits'|'feature_disabled', scope, retry_after_seconds}.
--   p_count            — count this request against the rate limits (AI-using requests only)
--   p_check_overdraft  — enforce the in-case overdraft cap (charged, non-free requests only)
create or replace function public.sim_request_guard(
  p_user uuid, p_encounter uuid, p_count boolean default true, p_check_overdraft boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_now  timestamptz := now();
  v_min  timestamptz := date_trunc('minute', v_now);
  v_day  timestamptz := (date_trunc('day', v_now at time zone 'utc')) at time zone 'utc';
  v_next_day int := greatest(1, extract(epoch from (v_day + interval '1 day' - v_now))::int);
  v_n int; v_bal numeric; v_unpaid numeric;
begin
  if p_count and public._ai_limit('ai_kill_switch', 0) >= 1 then
    return jsonb_build_object('allowed', false, 'error', 'feature_disabled', 'retry_after_seconds', 300);
  end if;

  if p_count then
    insert into public.ai_rate_counters as c (scope, window_start, count)
      values ('sim:u:' || p_user || ':m', v_min, 1)
      on conflict (scope, window_start) do update set count = c.count + 1
      returning c.count into v_n;
    if v_n > public._ai_limit('sim_requests_per_minute', 40) then
      return jsonb_build_object('allowed', false, 'error', 'rate_limited', 'scope', 'minute',
        'retry_after_seconds', greatest(1, 60 - extract(second from v_now)::int));
    end if;

    insert into public.ai_rate_counters as c (scope, window_start, count)
      values ('sim:u:' || p_user || ':d', v_day, 1)
      on conflict (scope, window_start) do update set count = c.count + 1
      returning c.count into v_n;
    if v_n > public._ai_limit('sim_requests_per_day', 1500) then
      return jsonb_build_object('allowed', false, 'error', 'rate_limited', 'scope', 'day',
        'retry_after_seconds', v_next_day);
    end if;

    insert into public.ai_rate_counters as c (scope, window_start, count)
      values ('ai:global:d', v_day, 1)
      on conflict (scope, window_start) do update set count = c.count + 1
      returning c.count into v_n;
    if v_n > public._ai_limit('global_ai_requests_per_day', 50000) then
      return jsonb_build_object('allowed', false, 'error', 'rate_limited', 'scope', 'global',
        'retry_after_seconds', least(v_next_day, 3600));
    end if;
  end if;

  -- In-case overdraft cap. credits_gate lets a running case continue at 0 credits
  -- (so a case is never cut off mid-way); this bounds how far below zero one
  -- encounter can go. The free case (charge=false) never reaches here.
  if p_check_overdraft and p_encounter is not null then
    select free_credits + paid_credits into v_bal from public.credit_accounts where user_id = p_user;
    if coalesce(v_bal, 0) <= 0 then
      select coalesce(sum((meta->>'unpaid')::numeric), 0) into v_unpaid
        from public.credit_ledger
       where user_id = p_user and kind = 'charge'
         and (ref = p_encounter::text or ref like p_encounter::text || ':%');
      if v_unpaid >= public._ai_limit('in_case_overdraft_credits', 100) then
        return jsonb_build_object('allowed', false, 'error', 'insufficient_credits');
      end if;
    end if;
  end if;

  return jsonb_build_object('allowed', true);
end $$;

-- ---- Idempotent charge --------------------------------------------------------
-- Request-scoped refs look like '<encounter_id>:<request_id>[:part]'. Legacy refs
-- (bare encounter ids, image refs) contain no ':' and are unaffected.
create unique index if not exists credit_ledger_charge_ref_once
  on public.credit_ledger (ref) where kind = 'charge' and ref like '%:%';

-- Same pricing + deduction as credits_charge (it is called unchanged); only adds
-- "at most once per ref". A repeat returns the current balance with duplicate:true.
create or replace function public.credits_charge_once(
  p_user uuid, p_usd numeric, p_feature text, p_ref text, p_meta jsonb default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.credit_accounts;
begin
  if p_ref is null or position(':' in p_ref) = 0 then
    raise exception 'credits_charge_once requires a request-scoped ref (<encounter>:<request>)';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('credits_charge_once:' || p_ref, 0));
  if exists (select 1 from public.credit_ledger where kind = 'charge' and ref = p_ref) then
    select * into a from public.credit_accounts where user_id = p_user;
    return public._credits_json(a, public.is_pro(p_user)) || jsonb_build_object('duplicate', true);
  end if;
  return public.credits_charge(p_user, p_usd, p_feature, p_ref, p_meta);
end $$;

-- ---- Request de-duplication -------------------------------------------------------
create table if not exists public.sim_requests (
  encounter_id uuid        not null references public.simulator_encounters(id) on delete cascade,
  request_id   text        not null check (length(request_id) between 8 and 64),
  user_id      uuid        not null,
  status       text        not null check (status in ('processing', 'done', 'failed')),
  response     jsonb,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  primary key (encounter_id, request_id)
);
create index if not exists sim_requests_created_idx on public.sim_requests (created_at);
alter table public.sim_requests enable row level security;      -- service role only

-- {state:'new'} → caller processes it; {state:'processing'} → same id still running;
-- {state:'done', response} → replay the stored response. A 'failed' request, or one
-- stuck 'processing' for > p_stale_seconds (crashed isolate), may be re-claimed.
create or replace function public.sim_request_claim(
  p_encounter uuid, p_request text, p_user uuid, p_stale_seconds int default 90)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r public.sim_requests;
begin
  insert into public.sim_requests (encounter_id, request_id, user_id, status)
    values (p_encounter, p_request, p_user, 'processing')
    on conflict (encounter_id, request_id) do nothing;
  if found then return jsonb_build_object('state', 'new'); end if;

  select * into r from public.sim_requests
   where encounter_id = p_encounter and request_id = p_request for update;
  if r.user_id <> p_user then return jsonb_build_object('state', 'forbidden'); end if;
  if r.status = 'done' then return jsonb_build_object('state', 'done', 'response', r.response); end if;
  if r.status = 'processing' and r.updated_at > now() - make_interval(secs => p_stale_seconds) then
    return jsonb_build_object('state', 'processing');
  end if;
  update public.sim_requests set status = 'processing', updated_at = now(), response = null
   where encounter_id = p_encounter and request_id = p_request;
  return jsonb_build_object('state', 'new', 'reclaimed', true);
end $$;

create or replace function public.sim_request_finish(
  p_encounter uuid, p_request text, p_ok boolean, p_response jsonb default null)
returns void language sql security definer set search_path = public as $$
  update public.sim_requests
     set status = case when p_ok then 'done' else 'failed' end,
         response = case when p_ok then p_response else null end,
         updated_at = now()
   where encounter_id = p_encounter and request_id = p_request;
$$;

-- ---- Privileges: service role only (Supabase grants new functions to anon/authenticated by default)
revoke all on function public._ai_limit(text, numeric)                              from public, anon, authenticated;
revoke all on function public.sim_request_guard(uuid, uuid, boolean, boolean)       from public, anon, authenticated;
revoke all on function public.credits_charge_once(uuid, numeric, text, text, jsonb) from public, anon, authenticated;
revoke all on function public.sim_request_claim(uuid, text, uuid, int)              from public, anon, authenticated;
revoke all on function public.sim_request_finish(uuid, text, boolean, jsonb)        from public, anon, authenticated;
grant execute on function public._ai_limit(text, numeric)                              to service_role;
grant execute on function public.sim_request_guard(uuid, uuid, boolean, boolean)       to service_role;
grant execute on function public.credits_charge_once(uuid, numeric, text, text, jsonb) to service_role;
grant execute on function public.sim_request_claim(uuid, text, uuid, int)              to service_role;
grant execute on function public.sim_request_finish(uuid, text, boolean, jsonb)        to service_role;
revoke all on table public.ai_limit_config, public.ai_rate_counters, public.sim_requests from anon, authenticated;

-- ---- DOWN (manual rollback; the new edge functions fall back to legacy behaviour
--      when these functions are missing, so roll back functions FIRST if needed) --
-- drop function if exists public.sim_request_finish(uuid, text, boolean, jsonb);
-- drop function if exists public.sim_request_claim(uuid, text, uuid, int);
-- drop table    if exists public.sim_requests;
-- drop function if exists public.credits_charge_once(uuid, numeric, text, text, jsonb);
-- drop index    if exists public.credit_ledger_charge_ref_once;
-- drop function if exists public.sim_request_guard(uuid, uuid, boolean, boolean);
-- drop table    if exists public.ai_rate_counters;
-- drop function if exists public._ai_limit(text, numeric);
-- drop table    if exists public.ai_limit_config;
