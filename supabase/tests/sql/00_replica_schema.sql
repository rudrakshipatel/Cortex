-- LOCAL TEST REPLICA ONLY — never run against Supabase.
-- Minimal copy of the live Curion schema (taken from information_schema / pg_proc
-- on 2026-12-17) needed to test supabase/migrations/20261217*.sql on a throwaway
-- local Postgres: Supabase roles, auth.uid(), the touched tables, live policies
-- and the live credit functions.
do $$ begin
  create role anon nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin; exception when duplicate_object then null; end $$;
do $$ begin create role service_role nologin bypassrls; exception when duplicate_object then null; end $$;
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key);
create or replace function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
grant usage on schema auth to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
grant usage on schema public to anon, authenticated, service_role;
-- Supabase default: new public functions/tables are granted to anon/authenticated/service_role.
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;

create table public.admins (id uuid primary key);
create table public.app_flags (key text primary key, enabled boolean not null default false, updated_at timestamptz not null default now());
create table public.content (id uuid primary key default gen_random_uuid(), kind text not null check (kind in ('mcq','clinical','mastery','daily')), payload jsonb not null, created_at timestamptz not null default now());
create table public.credit_accounts (user_id uuid primary key references auth.users(id) on delete cascade, free_credits numeric not null default 0, free_period_end timestamptz, paid_credits numeric not null default 0, updated_at timestamptz not null default now(), plan_phase text, carry_free numeric not null default 0, free_allowance numeric not null default 1000);
create table public.credit_ledger (id bigserial primary key, user_id uuid not null references auth.users(id) on delete cascade, kind text not null check (kind in ('monthly_grant','monthly_expire','topup','charge','adjust')), free_delta numeric not null default 0, paid_delta numeric not null default 0, usd_cost numeric, feature text, ref text, meta jsonb, created_at timestamptz not null default now());
create index credit_ledger_user_idx on public.credit_ledger (user_id, created_at desc);
create unique index credit_ledger_topup_once on public.credit_ledger (ref) where kind = 'topup';
create unique index credit_ledger_grant_once on public.credit_ledger (ref) where kind = 'monthly_grant' and ref is not null;
create table public.profiles (user_id uuid primary key, state jsonb not null default '{}', updated_at timestamptz not null default now());
create table public.simulator_cases (id uuid primary key default gen_random_uuid(), slug text unique not null, title text not null, intro jsonb not null default '{}', truth jsonb not null default '{}', rubric jsonb not null default '{}', is_published boolean not null default false, created_at timestamptz not null default now(), is_free boolean not null default false);
create table public.simulator_encounters (id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id) on delete cascade, case_id uuid not null references public.simulator_cases(id) on delete cascade, status text not null default 'active', phase text not null default 'intro', started_at timestamptz not null default now(), ended_at timestamptz, score jsonb, debrief text);
create index idx_sim_encounters_user on public.simulator_encounters (user_id);
create table public.simulator_encounter_events (id bigserial primary key, encounter_id uuid not null references public.simulator_encounters(id) on delete cascade, ts timestamptz not null default now(), event_type text not null, interpreted_intent text, score_delta numeric not null default 0, payload jsonb);
create index idx_sim_events_encounter on public.simulator_encounter_events (encounter_id);
create table public.simulator_patient_state (encounter_id uuid primary key references public.simulator_encounters(id) on delete cascade, vitals jsonb not null default '{}', stage text not null default 'baseline', updated_at timestamptz not null default now(), state jsonb not null default '{}');
create table public.simulator_model_calls (id uuid primary key default gen_random_uuid(), encounter_id uuid not null references public.simulator_encounters(id) on delete cascade, log jsonb not null default '{}', created_at timestamptz not null default now());
create table public.simulator_performance (id uuid primary key default gen_random_uuid(), encounter_id uuid not null references public.simulator_encounters(id) on delete cascade, user_id uuid, case_id uuid, overall_score integer not null default 0, category_scores jsonb not null default '{}', detail jsonb not null default '{}', created_at timestamptz not null default now());
create index simulator_performance_encounter_idx on public.simulator_performance (encounter_id);
create table public.subscribers (user_id uuid primary key references auth.users(id) on delete cascade, entitlement text not null default 'pro', is_active boolean not null default false, expires_at timestamptz, rc_app_user_id text, updated_at timestamptz not null default now());
create table public.devices (id uuid primary key default gen_random_uuid(), apns_token text unique not null, created_at timestamptz not null default now(), timezone text, platform text not null default 'ios', user_id uuid, updated_at timestamptz not null default now());
create table public.referral_rewards (user_id uuid primary key references auth.users(id) on delete cascade, granted_at timestamptz not null default now());
create table public.promo_codes (code text primary key);
create table public.promo_redemptions (code text not null references public.promo_codes(code) on delete cascade, user_id uuid not null references auth.users(id) on delete cascade, claimed_at timestamptz not null default now(), primary key (code, user_id));
create table public.broadcasts (id uuid primary key default gen_random_uuid(), kind text not null, created_by uuid references auth.users(id) on delete set null, created_at timestamptz not null default now());

-- live policies (verbatim expressions)
alter table public.admins enable row level security;
alter table public.content enable row level security;
alter table public.credit_accounts enable row level security;
alter table public.credit_ledger enable row level security;
alter table public.profiles enable row level security;
alter table public.simulator_cases enable row level security;
alter table public.simulator_encounter_events enable row level security;
alter table public.simulator_encounters enable row level security;
alter table public.simulator_model_calls enable row level security;
alter table public.simulator_patient_state enable row level security;
alter table public.simulator_performance enable row level security;
alter table public.subscribers enable row level security;
alter table public.devices enable row level security;
alter table public.referral_rewards enable row level security;
alter table public.promo_redemptions enable row level security;
create policy "self admin read" on public.admins for select to authenticated using (id = auth.uid());
create policy "admin write content" on public.content for all to authenticated using (exists (select 1 from admins a where a.id = auth.uid())) with check (exists (select 1 from admins a where a.id = auth.uid()));
create policy "own credits read" on public.credit_accounts for select to authenticated using (user_id = auth.uid());
create policy "own ledger read" on public.credit_ledger for select to authenticated using (user_id = auth.uid());
create policy "own profile" on public.profiles for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "admin manage simulator cases" on public.simulator_cases for all to authenticated using (exists (select 1 from admins a where a.id = auth.uid())) with check (exists (select 1 from admins a where a.id = auth.uid()));
create policy "own events" on public.simulator_encounter_events for select to authenticated using (exists (select 1 from simulator_encounters e where e.id = simulator_encounter_events.encounter_id and e.user_id = auth.uid()));
create policy "own encounters" on public.simulator_encounters for select to authenticated using (user_id = auth.uid());
create policy "own model calls" on public.simulator_model_calls for select to authenticated using (exists (select 1 from simulator_encounters e where e.id = simulator_model_calls.encounter_id and e.user_id = auth.uid()));
create policy "own patient state" on public.simulator_patient_state for select to authenticated using (exists (select 1 from simulator_encounters e where e.id = simulator_patient_state.encounter_id and e.user_id = auth.uid()));
create policy "own performance" on public.simulator_performance for select to authenticated using (user_id = (select auth.uid()));
create policy "own subscription read" on public.subscribers for select to authenticated using (user_id = auth.uid());

-- live credit functions (verbatim bodies, 2026-12-17)
create or replace function public.is_pro(p_uid uuid) returns boolean language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.subscribers s where s.user_id = p_uid and s.is_active and (s.expires_at is null or s.expires_at > now())); $$;
create or replace function public.credits_enabled() returns boolean language sql stable security definer set search_path to 'public' as $$
  select coalesce((select enabled from public.app_flags where key = 'credits_enabled'), false); $$;
create or replace function public._credits_json(a credit_accounts, p_pro boolean) returns jsonb language sql immutable set search_path to 'public' as $$
  select jsonb_build_object('free', round(a.free_credits, 2), 'paid', round(a.paid_credits, 2), 'total', round(a.free_credits + a.paid_credits, 2),
    'free_period_end', a.free_period_end, 'monthly_free', 1000, 'allowance', a.free_allowance, 'trial', p_pro and coalesce(a.plan_phase, '') = 'trial',
    'min_to_start', 10, 'is_pro', p_pro, 'usd_per_credit', 0.01); $$;
create or replace function public._credits_carry(a credit_accounts) returns numeric language sql immutable set search_path to 'public' as $$
  select case when c <= 10 then c else 0 end from (select case when a.free_credits > 0 then a.free_credits else a.carry_free end as c) x; $$;
create or replace function public._credits_new_period(a credit_accounts, p_grant numeric, p_end timestamptz, p_phase text, p_ref text default null, p_meta jsonb default '{}', p_carry boolean default true)
returns credit_accounts language plpgsql security definer set search_path to 'public' as $$
declare v_carry numeric := case when p_carry then public._credits_carry(a) else 0 end;
begin
  if a.free_credits <> 0 then insert into public.credit_ledger(user_id, kind, free_delta) values (a.user_id, 'monthly_expire', -a.free_credits); end if;
  insert into public.credit_ledger(user_id, kind, free_delta, ref, meta) values (a.user_id, 'monthly_grant', p_grant + v_carry, p_ref,
    coalesce(p_meta, '{}'::jsonb) || jsonb_build_object('period_end', p_end, 'phase', p_phase, 'carry', v_carry));
  update public.credit_accounts set free_credits = p_grant + v_carry, free_allowance = p_grant, free_period_end = p_end, plan_phase = p_phase, carry_free = 0, updated_at = now()
   where user_id = a.user_id returning * into a;
  return a;
end $$;
create or replace function public._credits_refresh(p_uid uuid) returns credit_accounts language plpgsql security definer set search_path to 'public' as $$
declare a public.credit_accounts; v_pro boolean := public.is_pro(p_uid); v_end timestamptz;
begin
  insert into public.credit_accounts(user_id) values (p_uid) on conflict (user_id) do nothing;
  select * into a from public.credit_accounts where user_id = p_uid for update;
  if v_pro then
    if a.plan_phase = 'trial' then return a; end if;
    if a.free_period_end is null or a.free_period_end <= now() then
      v_end := coalesce(a.free_period_end, now());
      while v_end <= now() loop v_end := v_end + interval '1 month'; end loop;
      a := public._credits_new_period(a, 1000, v_end, 'paid');
    end if;
  elsif a.free_credits <> 0 or a.free_period_end is not null then
    if a.free_credits <> 0 then insert into public.credit_ledger(user_id, kind, free_delta) values (p_uid, 'monthly_expire', -a.free_credits); end if;
    update public.credit_accounts set carry_free = case when a.free_credits > 0 and a.free_credits <= 10 then a.free_credits else carry_free end,
           free_credits = 0, free_period_end = null, updated_at = now() where user_id = p_uid returning * into a;
  end if;
  return a;
end $$;
create or replace function public.credits_charge(p_user uuid, p_usd numeric, p_feature text, p_ref text default null, p_meta jsonb default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare a public.credit_accounts; v_cost numeric; v_free numeric; v_paid numeric;
begin
  a := public._credits_refresh(p_user);
  v_cost := greatest(coalesce(p_usd, 0), 0) / 0.01;
  if not public.credits_enabled() then v_cost := 0; end if;
  if v_cost = 0 then return public._credits_json(a, public.is_pro(p_user)); end if;
  v_free := least(a.free_credits, v_cost);
  v_paid := least(a.paid_credits, v_cost - v_free);
  update public.credit_accounts set free_credits = free_credits - v_free, paid_credits = paid_credits - v_paid, updated_at = now()
   where user_id = p_user returning * into a;
  insert into public.credit_ledger(user_id, kind, free_delta, paid_delta, usd_cost, feature, ref, meta)
    values (p_user, 'charge', -v_free, -v_paid, p_usd, p_feature, p_ref,
            coalesce(p_meta, '{}'::jsonb) || jsonb_build_object('credits', round(v_cost, 4), 'unpaid', round(v_cost - v_free - v_paid, 4)));
  return public._credits_json(a, public.is_pro(p_user));
end $$;
create or replace function public.strip_case(p jsonb) returns jsonb language sql immutable set search_path to 'public' as $$
  select (p - 'outcomeTitle' - 'outcomeBody' - 'mentorInsight') || jsonb_build_object(
    'diagnoses', coalesce((select jsonb_agg(e - 'correct' - 'rationale' - 'tag') from jsonb_array_elements(p->'diagnoses') e), '[]'::jsonb),
    'tests', coalesce((select jsonb_agg(e - 'helpful' - 'rationale' - 'tag') from jsonb_array_elements(p->'tests') e), '[]'::jsonb),
    'treatments', coalesce((select jsonb_agg(e - 'appropriate' - 'rationale' - 'tag') from jsonb_array_elements(p->'treatments') e), '[]'::jsonb)); $$;
create or replace function public.strip_answers(p jsonb) returns jsonb language sql immutable set search_path to 'public' as $$
  select case when p ? 'case' then jsonb_set(p, '{case}', public.strip_case(p->'case')) else public.strip_case(p) end; $$;
create or replace function public.get_cases() returns table(id uuid, kind text, payload jsonb) language sql stable security definer set search_path to 'public' as $$
  select c.id, c.kind, public.strip_answers(c.payload) from public.content c where c.kind <> 'mcq' order by c.created_at asc; $$;
create or replace function public.register_push_device(p_token text, p_timezone text, p_platform text) returns void language sql security definer set search_path to 'public' as $$
  insert into public.devices (apns_token, timezone, platform, user_id, updated_at)
  select p_token, (select name from pg_timezone_names where name = p_timezone), case when p_platform = 'android' then 'android' else 'ios' end, auth.uid(), now()
  where coalesce(nullif(trim(p_token), ''), '') <> '' and length(p_token) <= 4096
  on conflict (apns_token) do update set timezone = excluded.timezone, platform = excluded.platform, user_id = coalesce(excluded.user_id, public.devices.user_id), updated_at = now(); $$;
insert into public.app_flags(key, enabled) values ('credits_enabled', true);

-- live sim_start_encounter (verbatim body + ACL, 2026-12-17) — migration 7 replaces it
create or replace function public.sim_start_encounter(p_case uuid)
 returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare v_id uuid; v_intro jsonb; v_vitals jsonb; v_is_free boolean; v_acct public.credit_accounts;
        v_uid uuid := auth.uid(); v_pro boolean; v_admin boolean;
begin
  if v_uid is null then raise exception 'not_signed_in'; end if;

  select intro, coalesce(truth->'vital_signs','{}'::jsonb), coalesce(is_free, false)
    into v_intro, v_vitals, v_is_free
    from public.simulator_cases where id = p_case and is_published;
  if v_intro is null then raise exception 'case_not_found'; end if;

  v_pro   := public.is_pro(v_uid);
  v_admin := exists (select 1 from public.admins where id = v_uid);

  -- One-free-case enforcement: a non-Pro user may OPEN the free case only once.
  if v_is_free and not v_pro and not v_admin then
    if exists (select 1 from public.simulator_encounters e
                where e.user_id = v_uid and e.case_id = p_case) then
      raise exception 'free_case_used';
    end if;
  end if;

  -- Every non-free case needs Pro while credits are off.
  if not v_is_free and not v_pro and not v_admin and not public.credits_enabled() then
    raise exception 'pro_required';
  end if;

  -- Credits on: every non-free case needs MORE than 10 credits to start.
  if public.credits_enabled() and not (v_is_free and not v_pro) and not v_admin then
    v_acct := public._credits_refresh(v_uid);
    if v_acct.free_credits + v_acct.paid_credits <= 10 then raise exception 'insufficient_credits'; end if;
  end if;

  insert into public.simulator_encounters(user_id, case_id, phase)
    values (v_uid, p_case, 'history')
    returning id into v_id;
  insert into public.simulator_patient_state(encounter_id, vitals)
    values (v_id, v_vitals);
  insert into public.simulator_encounter_events(encounter_id, event_type, interpreted_intent)
    values (v_id, 'PHASE', 'history');
  return jsonb_build_object('encounter_id', v_id, 'intro', v_intro);
end $function$;
revoke all on function public.sim_start_encounter(uuid) from public, anon;
grant execute on function public.sim_start_encounter(uuid) to authenticated, service_role;

-- 2026-12-24: the live price list and subscription event (verbatim body).
create table public.ai_price_list (key text primary key, usd numeric(14,10) not null, unit text not null default 'token', note text, updated_at timestamptz not null default now());
create or replace function public.credits_on_subscription(p_user uuid, p_event_id text, p_trial boolean, p_trial_credits numeric, p_trial_end timestamptz)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare a public.credit_accounts;
begin
  a := public._credits_refresh(p_user);
  if p_event_id is not null and p_event_id <> '' and exists (
    select 1 from public.credit_ledger where kind = 'monthly_grant' and ref = p_event_id
  ) then
    return public._credits_json(a, public.is_pro(p_user)) || jsonb_build_object('duplicate', true);
  end if;
  if p_trial then
    if a.plan_phase = 'trial' and a.free_period_end > now() then
      update public.credit_accounts set free_period_end = coalesce(p_trial_end, free_period_end), updated_at = now()
       where user_id = p_user returning * into a;
    else
      a := public._credits_new_period(a, p_trial_credits, p_trial_end, 'trial', p_event_id,
                                      jsonb_build_object('trial', true), false);
    end if;
  elsif a.plan_phase = 'paid' and a.free_period_end > now() + interval '1 month' - interval '1 day' then
    null;   -- the lazy refill already started this period
  else
    a := public._credits_new_period(a, 1000, now() + interval '1 month', 'paid', p_event_id);
  end if;
  return public._credits_json(a, public.is_pro(p_user));
end $$;
