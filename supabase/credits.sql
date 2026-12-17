-- ============================================================================
-- ⚠️  HISTORICAL SETUP SCRIPT — DO NOT RE-RUN AGAINST PRODUCTION  (marked 2026-12-17)
-- This file is kept as a record of how the schema was first built. It is already
-- applied to the live project, and later changes (security_hardening.sql, the
-- live credit/simulator function bodies, and supabase/migrations/*) have moved on
-- from it. Re-running it would silently REVERT those changes (e.g. re-grant
-- functions to anon, restore old function bodies, re-open policies).
-- All new schema changes go in supabase/migrations/ — see
-- docs/production-readiness/MIGRATIONS.md.
-- ============================================================================
-- =============================================================================
-- Curion — AI credits
--
-- Rules (product decision 2026-12-03):
--   • 1 credit = US$0.01 of real AI cost. No markup. (Was $0.10 until the ×10
--     rescale of 2026-12-04 — see credits_x10.sql for migrating live balances.)
--   • Pro (monthly AND yearly) gets 1,000 FREE credits every month (= $10 of AI).
--     Free credits do NOT carry over: they reset to 1,000 each monthly period.
--   • Top-up packs (consumable IAPs) add PAID credits that never expire.
--       com.docriddles.cortex.credits500  →   500 credits  ($10)
--       com.docriddles.cortex.credits1000 → 1,000 credits  ($20)
--       com.docriddles.cortex.credits2000 → 2,000 credits  ($35)
--   • Free credits are always spent first, then paid credits.
--   • Free trials (decided 2026-12-06): monthly plan's 3-day trial = 50 credits,
--     yearly plan's 7-day trial = 100 credits. Converting to paid (or any paid
--     purchase / renewal) starts a fresh period with 1,000.
--   • A simulator case can only be STARTED with MORE than 10 credits. A running
--     case is never stopped for credits: it may run the balance down to 0.
--   • At each new period, unused free credits expire — unless 10 or fewer are
--     left, in which case they carry over (e.g. 2 left → next month 1,002).
--   • Everything that calls an AI model costs credits (simulator voice/turns,
--     investigation results, debrief, Ask Dr. Vix, images) — EXCEPT a non-Pro
--     user's one free simulator case, which stays free.
--
-- Edge functions meter the real usage (tokens / TTS characters / STT seconds /
-- images), price it with ai_price_list, and call credits_charge(). All writes go
-- through SECURITY DEFINER functions; clients can only read their own balance.
--
-- Run after simulator.sql (uses public.is_pro and public.simulator_cases).
-- Safe to re-run.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 0. Master switch. While OFF nothing is gated or charged (behaves exactly as
--    before credits). Turn ON the day the app update with the Credits UI ships:
--      update public.app_flags set enabled = true where key = 'credits_enabled';
-- ---------------------------------------------------------------------------
create table if not exists public.app_flags (
  key        text primary key,
  enabled    boolean not null default false,
  updated_at timestamptz not null default now()
);
alter table public.app_flags enable row level security;   -- service role only
insert into public.app_flags(key, enabled) values ('credits_enabled', false)
on conflict (key) do nothing;

create or replace function public.credits_enabled()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select enabled from public.app_flags where key = 'credits_enabled'), false);
$$;

-- ---------------------------------------------------------------------------
-- 1. Price list — EDIT THESE to match your provider plans (USD).
-- ---------------------------------------------------------------------------
create table if not exists public.ai_price_list (
  key        text primary key,          -- e.g. 'gemini-2.5-flash:in'
  usd        numeric(14,10) not null,   -- price per `unit`
  unit       text not null,             -- what one `usd` buys (see note)
  note       text,
  updated_at timestamptz not null default now()
);
alter table public.ai_price_list enable row level security;   -- service role only

insert into public.ai_price_list(key, usd, unit, note) values
  -- Text models: price per ONE token (list price per 1M ÷ 1,000,000).
  ('gemini-2.5-flash:in',   0.0000003,  'token', 'Google list price $0.30 / 1M input tokens (text)'),
  ('gemini-2.5-flash:out',  0.0000025,  'token', 'Google list price $2.50 / 1M output tokens (incl. thinking)'),
  ('gemini-2.0-flash:in',   0.0000001,  'token', 'Google list price $0.10 / 1M input tokens'),
  ('gemini-2.0-flash:out',  0.0000004,  'token', 'Google list price $0.40 / 1M output tokens'),
  ('gpt-4o-mini:in',        0.00000015, 'token', 'OpenAI list price $0.15 / 1M input tokens'),
  ('gpt-4o-mini:out',       0.0000006,  'token', 'OpenAI list price $0.60 / 1M output tokens'),
  ('default:in',            0.0000003,  'token', 'Fallback for any unlisted text model'),
  ('default:out',           0.0000025,  'token', 'Fallback for any unlisted text model'),
  -- Speech: ElevenLabs official API prices (Deepgram row is an unused fallback).
  ('tts:elevenlabs',        0.0000476,  'char',   'ElevenLabs Flash v2.5: 0.2382 credits/char x $0.0002 (owner rule: $1 = 5,000 ElevenLabs credits)'),
  ('stt:elevenlabs',        0.0000728,  'second', 'ElevenLabs Scribe v2 Realtime: 1,310 credits/hour x $0.0002 = $0.262/hour (owner rule)'),
  ('stt:deepgram',          0.0000717,  'second', 'PLACEHOLDER: Deepgram Nova-3 pre-recorded ≈ $0.0043/min'),
  ('tts:default',           0.0000476,  'char',   'Fallback for any unlisted TTS provider'),
  ('stt:default',           0.0000728,  'second', 'Fallback for any unlisted STT provider'),
  -- Images: price per generated image.
  ('image:gpt-image-1',     0.011,      'image',  'OpenAI gpt-image-1, 1024x1024, quality low'),
  ('image:default',         0.011,      'image',  'Fallback for any unlisted image model')
on conflict (key) do nothing;   -- never overwrite prices you have edited

-- ---------------------------------------------------------------------------
-- 2. Balances + ledger
-- ---------------------------------------------------------------------------
create table if not exists public.credit_accounts (
  user_id         uuid primary key references auth.users(id) on delete cascade,
  free_credits    numeric(12,4) not null default 0,   -- monthly Pro allowance left
  free_period_end timestamptz,                        -- when the allowance next resets
  paid_credits    numeric(12,4) not null default 0,   -- purchased, never expire
  updated_at      timestamptz not null default now()
);
alter table public.credit_accounts add column if not exists plan_phase text;      -- 'trial' | 'paid' | null
alter table public.credit_accounts add column if not exists carry_free numeric(12,4) not null default 0;  -- ≤10 left when Pro lapsed
alter table public.credit_accounts add column if not exists free_allowance numeric(12,4) not null default 1000; -- size of the current grant
alter table public.credit_accounts enable row level security;
drop policy if exists "own credits read" on public.credit_accounts;
create policy "own credits read" on public.credit_accounts
  for select to authenticated using (user_id = auth.uid());

create table if not exists public.credit_ledger (
  id          bigserial primary key,
  user_id     uuid not null references auth.users(id) on delete cascade,
  kind        text not null check (kind in ('monthly_grant','monthly_expire','topup','charge','adjust')),
  free_delta  numeric(12,4) not null default 0,
  paid_delta  numeric(12,4) not null default 0,
  usd_cost    numeric(14,8),            -- real AI cost behind a charge
  feature     text,                     -- 'sim_voice', 'sim_turn', 'debrief', 'ask_ai', 'image', …
  ref         text,                     -- encounter id / store transaction id
  meta        jsonb,
  created_at  timestamptz not null default now()
);
-- A RevenueCat event can only start one period (webhook retries are safe).
create unique index if not exists credit_ledger_grant_once
  on public.credit_ledger(ref) where kind = 'monthly_grant' and ref is not null;
create index if not exists credit_ledger_user_idx on public.credit_ledger(user_id, created_at desc);
-- A store transaction can only ever be credited once (webhook retries are safe).
create unique index if not exists credit_ledger_topup_once
  on public.credit_ledger(ref) where kind = 'topup';
alter table public.credit_ledger enable row level security;
drop policy if exists "own ledger read" on public.credit_ledger;
create policy "own ledger read" on public.credit_ledger
  for select to authenticated using (user_id = auth.uid());

-- ---------------------------------------------------------------------------
-- 3. Monthly allowance (lazy): call before every read/charge.
--    Paid Pro → refilled to 1,000 whenever its period has ended; the period is
--    anchored to the first grant and advances one month at a time, so yearly
--    subscribers get 1,000 every month too. 10 or fewer unused free credits carry
--    over; more than 10 expire. During a TRIAL nothing refills here (the webhook
--    owns trial grants and the trial → paid switch). Not Pro → allowance is 0
--    (10 or fewer are remembered in carry_free for when they come back).
-- ---------------------------------------------------------------------------
create or replace function public._credits_carry(a public.credit_accounts)
returns numeric language sql immutable as $$
  select case when c <= 10 then c else 0 end
    from (select case when a.free_credits > 0 then a.free_credits else a.carry_free end as c) x;
$$;

create or replace function public._credits_new_period(
  a public.credit_accounts, p_grant numeric, p_end timestamptz, p_phase text,
  p_ref text default null, p_meta jsonb default '{}'::jsonb, p_carry boolean default true)
returns public.credit_accounts
language plpgsql security definer set search_path = public as $$
declare v_carry numeric := case when p_carry then public._credits_carry(a) else 0 end;
begin
  if a.free_credits <> 0 then
    insert into public.credit_ledger(user_id, kind, free_delta)
      values (a.user_id, 'monthly_expire', -a.free_credits);
  end if;
  insert into public.credit_ledger(user_id, kind, free_delta, ref, meta)
    values (a.user_id, 'monthly_grant', p_grant + v_carry, p_ref,
            coalesce(p_meta, '{}'::jsonb) || jsonb_build_object('period_end', p_end, 'phase', p_phase,
                                                                'carry', v_carry));
  update public.credit_accounts
     set free_credits = p_grant + v_carry, free_allowance = p_grant, free_period_end = p_end,
         plan_phase = p_phase, carry_free = 0, updated_at = now()
   where user_id = a.user_id returning * into a;
  return a;
end $$;
revoke all on function public._credits_new_period(public.credit_accounts, numeric, timestamptz, text, text, jsonb, boolean)
  from public, anon, authenticated;

create or replace function public._credits_refresh(p_uid uuid)
returns public.credit_accounts
language plpgsql security definer set search_path = public as $$
declare a public.credit_accounts; v_pro boolean := public.is_pro(p_uid); v_end timestamptz;
begin
  insert into public.credit_accounts(user_id) values (p_uid) on conflict (user_id) do nothing;
  select * into a from public.credit_accounts where user_id = p_uid for update;

  if v_pro then
    if a.plan_phase = 'trial' then return a; end if;     -- trial: webhook-managed
    if a.free_period_end is null or a.free_period_end <= now() then
      v_end := coalesce(a.free_period_end, now());
      while v_end <= now() loop v_end := v_end + interval '1 month'; end loop;
      a := public._credits_new_period(a, 1000, v_end, 'paid');
    end if;
  elsif a.free_credits <> 0 or a.free_period_end is not null then
    -- Subscription / trial ended: the unused allowance lapses (paid credits stay).
    -- 10 or fewer are remembered so they carry over if Pro starts again.
    if a.free_credits <> 0 then
      insert into public.credit_ledger(user_id, kind, free_delta)
        values (p_uid, 'monthly_expire', -a.free_credits);
    end if;
    update public.credit_accounts
       set carry_free = case when a.free_credits > 0 and a.free_credits <= 10 then a.free_credits else carry_free end,
           free_credits = 0, free_period_end = null, updated_at = now()
     where user_id = p_uid returning * into a;
  end if;
  return a;
end $$;
revoke all on function public._credits_refresh(uuid) from public, anon, authenticated;

create or replace function public._credits_json(a public.credit_accounts, p_pro boolean)
returns jsonb language sql immutable as $$
  select jsonb_build_object(
    'free',            round(a.free_credits, 2),
    'paid',            round(a.paid_credits, 2),
    'total',           round(a.free_credits + a.paid_credits, 2),
    'free_period_end', a.free_period_end,
    'monthly_free',    1000,
    'allowance',       a.free_allowance,
    'trial',           p_pro and coalesce(a.plan_phase, '') = 'trial',
    'min_to_start',    10,
    'is_pro',          p_pro,
    'usd_per_credit',  0.01);
$$;

-- ---------------------------------------------------------------------------
-- 4. Client RPC: my balance.
-- ---------------------------------------------------------------------------
create or replace function public.get_my_credits()
returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.credit_accounts;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  a := public._credits_refresh(auth.uid());
  -- `enabled` tells the app whether credits are live (switch in app_flags); while
  -- off, the app falls back to the old 30-simulator-cases-a-week Pro limit.
  return public._credits_json(a, public.is_pro(auth.uid()))
         || jsonb_build_object('enabled', public.credits_enabled());
end $$;
revoke all on function public.get_my_credits() from public, anon;
grant execute on function public.get_my_credits() to authenticated;

-- ---------------------------------------------------------------------------
-- 5. Server RPCs (service role only).
-- ---------------------------------------------------------------------------

-- May this user spend AI right now? `charge=false` means the call is free (a
-- non-Pro user on the one free simulator case).
create or replace function public.credits_gate(p_user uuid, p_case uuid default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.credit_accounts; v_pro boolean := public.is_pro(p_user); v_free_case boolean := false;
begin
  -- Credits switched off → everything allowed and free (pre-credits behaviour).
  if not public.credits_enabled() then
    return jsonb_build_object('allowed', true, 'charge', false, 'is_pro', v_pro, 'balance', null,
                              'disabled', true);
  end if;
  if p_case is not null then
    select coalesce(is_free, false) into v_free_case from public.simulator_cases where id = p_case;
  end if;
  a := public._credits_refresh(p_user);
  if coalesce(v_free_case, false) and not v_pro then
    return jsonb_build_object('allowed', true, 'charge', false, 'is_pro', v_pro,
                              'balance', round(a.free_credits + a.paid_credits, 2));
  end if;
  -- Inside a simulator case (an encounter for this case began in the last 24 h,
  -- including its debrief): NEVER stopped for credits — it may run down to 0.
  if p_case is not null and exists (
    select 1 from public.simulator_encounters e
     where e.user_id = p_user and e.case_id = p_case and e.started_at > now() - interval '24 hours'
  ) then
    return jsonb_build_object('allowed', true, 'charge', true, 'is_pro', v_pro,
                              'balance', round(a.free_credits + a.paid_credits, 2), 'in_case', true);
  end if;
  return jsonb_build_object('allowed', (a.free_credits + a.paid_credits) > 0, 'charge', true,
                            'is_pro', v_pro, 'balance', round(a.free_credits + a.paid_credits, 2));
end $$;
revoke all on function public.credits_gate(uuid, uuid) from public, anon, authenticated;
grant execute on function public.credits_gate(uuid, uuid) to service_role;

-- Deduct the real cost of an AI call: free credits first, then paid. Never goes
-- below zero (the last call that crosses zero is absorbed, the next is gated).
create or replace function public.credits_charge(
  p_user uuid, p_usd numeric, p_feature text, p_ref text default null, p_meta jsonb default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.credit_accounts; v_cost numeric; v_free numeric; v_paid numeric;
begin
  a := public._credits_refresh(p_user);
  v_cost := greatest(coalesce(p_usd, 0), 0) / 0.01;          -- 1 credit = $0.01
  -- Credits switched off → never deduct.
  if not public.credits_enabled() then v_cost := 0; end if;
  if v_cost = 0 then return public._credits_json(a, public.is_pro(p_user)); end if;
  v_free := least(a.free_credits, v_cost);
  v_paid := least(a.paid_credits, v_cost - v_free);
  update public.credit_accounts
     set free_credits = free_credits - v_free,
         paid_credits = paid_credits - v_paid,
         updated_at   = now()
   where user_id = p_user returning * into a;
  insert into public.credit_ledger(user_id, kind, free_delta, paid_delta, usd_cost, feature, ref, meta)
    values (p_user, 'charge', -v_free, -v_paid, p_usd, p_feature, p_ref,
            coalesce(p_meta, '{}'::jsonb) || jsonb_build_object('credits', round(v_cost, 4),
              'unpaid', round(v_cost - v_free - v_paid, 4)));
  return public._credits_json(a, public.is_pro(p_user));
end $$;
revoke all on function public.credits_charge(uuid, numeric, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.credits_charge(uuid, numeric, text, text, jsonb) to service_role;

-- Add a purchased top-up. Idempotent per store transaction id.
create or replace function public.credits_add_topup(
  p_user uuid, p_credits numeric, p_txn text, p_product text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.credit_accounts;
begin
  if p_txn is null or p_txn = '' then raise exception 'missing_transaction_id'; end if;
  a := public._credits_refresh(p_user);
  begin
    insert into public.credit_ledger(user_id, kind, paid_delta, feature, ref, meta)
      values (p_user, 'topup', p_credits, 'topup', p_txn, jsonb_build_object('product', p_product));
  exception when unique_violation then
    return public._credits_json(a, public.is_pro(p_user)) || jsonb_build_object('duplicate', true);
  end;
  update public.credit_accounts set paid_credits = paid_credits + p_credits, updated_at = now()
   where user_id = p_user returning * into a;
  return public._credits_json(a, public.is_pro(p_user));
end $$;
revoke all on function public.credits_add_topup(uuid, numeric, text, text) from public, anon, authenticated;
grant execute on function public.credits_add_topup(uuid, numeric, text, text) to service_role;

-- RevenueCat purchase / renewal (webhook). Idempotent per event id.
--   • trial start → the trial allowance (50 monthly / 100 yearly) until the trial ends
--   • paid purchase, renewal, or trial → paid conversion → fresh 1,000 period
--     (≤10 leftover carries over). A renewal right after the lazy monthly refill
--     (period started < 1 day ago) is skipped so it can't double-refill.
create or replace function public.credits_on_subscription(
  p_user uuid, p_event_id text, p_trial boolean, p_trial_credits numeric, p_trial_end timestamptz)
returns jsonb
language plpgsql security definer set search_path = public as $$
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
revoke all on function public.credits_on_subscription(uuid, text, boolean, numeric, timestamptz) from public, anon, authenticated;
grant execute on function public.credits_on_subscription(uuid, text, boolean, numeric, timestamptz) to service_role;

-- Start/refresh the monthly allowance right away (webhook, on subscribe/renew).
create or replace function public.credits_refresh(p_user uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.credit_accounts;
begin
  a := public._credits_refresh(p_user);
  return public._credits_json(a, public.is_pro(p_user));
end $$;
revoke all on function public.credits_refresh(uuid) from public, anon, authenticated;
grant execute on function public.credits_refresh(uuid) to service_role;

-- ---------------------------------------------------------------------------
-- 6. Starting a simulator case needs MORE than 10 credits (replaces the old Pro
--    "30 cases a week" client limit). The one free case stays free for non-Pro.
-- ---------------------------------------------------------------------------
create or replace function public.sim_start_encounter(p_case uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_intro jsonb; v_vitals jsonb; v_is_free boolean; v_acct public.credit_accounts;
begin
  select intro, coalesce(truth->'vital_signs','{}'::jsonb), coalesce(is_free, false)
    into v_intro, v_vitals, v_is_free
    from public.simulator_cases where id = p_case and is_published;
  if v_intro is null then raise exception 'case_not_found'; end if;

  -- One-free-case enforcement: a non-Pro user may OPEN the free case only once —
  -- any earlier encounter (finished or not) uses it up.
  if v_is_free and not public.is_pro(auth.uid()) then
    if exists (
      select 1 from public.simulator_encounters e
      where e.user_id = auth.uid() and e.case_id = p_case
    ) then
      raise exception 'free_case_used';
    end if;
  end if;

  -- Every other case needs MORE than 10 credits to start (a case usually costs
  -- more). Once started it is never stopped for credits (see credits_gate).
  if public.credits_enabled() and not (v_is_free and not public.is_pro(auth.uid())) then
    v_acct := public._credits_refresh(auth.uid());
    if v_acct.free_credits + v_acct.paid_credits <= 10 then raise exception 'insufficient_credits'; end if;
  end if;

  insert into public.simulator_encounters(user_id, case_id, phase)
    values (auth.uid(), p_case, 'history')
    returning id into v_id;
  insert into public.simulator_patient_state(encounter_id, vitals)
    values (v_id, v_vitals);
  insert into public.simulator_encounter_events(encounter_id, event_type, interpreted_intent)
    values (v_id, 'PHASE', 'history');
  return jsonb_build_object('encounter_id', v_id, 'intro', v_intro);
end $$;
