-- =============================================================================
-- 20261224000100 — Credit Analytics (Curion Admin ▸ Credit Analytics)
-- STATUS: APPLIED to production 2026-12-24 (owner approved).
--
-- Additive only. Balances, prices, allowances and the functions that charge or
-- grant credits are NOT changed.
--   • credit_ledger gets 3 nullable columns: the credits of a charge that went to
--     each AI provider. Filled by a trigger when a charge is recorded, and once here
--     for existing charges, from the usage already stored in the row's `meta`.
--     What is left (total − the three) is "Other / Unattributed".
--   • NEW index credit_ledger_kind_time_idx — a period is read from the index alone.
--   • NEW function admin_credit_analytics(days) — totals only, admins only.
-- Rollback: see the DOWN block at the end.
-- =============================================================================

alter table public.credit_ledger
  add column if not exists gemini_credits     numeric,
  add column if not exists elevenlabs_credits numeric,
  add column if not exists openai_credits     numeric;

-- ---- Who was used -----------------------------------------------------------
-- `meta` keys are written by _shared/credits.ts summarize():
--   "<model>:in" / "<model>:out" (tokens), "tts:<provider>:chars",
--   "stt:<provider>:sec", "image:<model>".
create or replace function public._credit_provider(p_key text)
returns text language sql immutable set search_path = public as $$
  select case
    when p_key ~* 'gemini|imagen'                                      then 'gemini'
    when p_key ~* 'elevenlabs|eleven_'                                 then 'elevenlabs'
    when p_key ~* '(^|:)(gpt|chatgpt|openai|whisper|dall-e|o[0-9])'    then 'openai'
    else 'other' end;
$$;

-- Splits the credits actually taken by one charge between the providers it used, by
-- each one's share of the cost (same price list and fallbacks as costOf()).
create or replace function public._credit_split(p_meta jsonb, p_credits numeric,
  out gemini numeric, out elevenlabs numeric, out openai numeric)
language sql stable security definer set search_path = public as $$
  with used as (
    select k.key, (k.value #>> '{}')::numeric as units,
           case when k.key like 'tts:%' or k.key like 'stt:%' then regexp_replace(k.key, ':[^:]*$', '') else k.key end as price_key,
           case when k.key like 'tts:%' then 'tts:default' when k.key like 'stt:%' then 'stt:default'
                when k.key like 'image:%' then 'image:default'
                when k.key like '%:in' then 'default:in' else 'default:out' end as fallback_key
      from jsonb_each(coalesce(p_meta, '{}'::jsonb)) k
     where jsonb_typeof(k.value) = 'number' and k.key like '%:%'
  ), cost as (
    select public._credit_provider(u.key) as provider,
           sum(u.units * coalesce((select usd from public.ai_price_list where key = u.price_key),
                                  (select usd from public.ai_price_list where key = u.fallback_key), 0)) as usd
      from used u group by 1
  ), total as (select sum(usd) as usd from cost)
  select coalesce(sum(p_credits * c.usd / nullif(t.usd, 0)) filter (where c.provider = 'gemini'), 0),
         coalesce(sum(p_credits * c.usd / nullif(t.usd, 0)) filter (where c.provider = 'elevenlabs'), 0),
         coalesce(sum(p_credits * c.usd / nullif(t.usd, 0)) filter (where c.provider = 'openai'), 0)
    from cost c cross join total t;
$$;

create or replace function public._credit_ledger_attribute()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.kind = 'charge' then
    begin
      select s.gemini, s.elevenlabs, s.openai
        into new.gemini_credits, new.elevenlabs_credits, new.openai_credits
        from public._credit_split(new.meta, -(new.free_delta + new.paid_delta)) s;
    exception when others then
      -- Analytics must never stop a charge: it stays unattributed.
      new.gemini_credits := null; new.elevenlabs_credits := null; new.openai_credits := null;
    end;
  end if;
  return new;
end $$;

drop trigger if exists credit_ledger_attribute on public.credit_ledger;
create trigger credit_ledger_attribute before insert on public.credit_ledger
  for each row execute function public._credit_ledger_attribute();

-- Existing charges: fills only the new columns.
update public.credit_ledger l
   set gemini_credits = s.gemini, elevenlabs_credits = s.elevenlabs, openai_credits = s.openai
  from (select c.id, x.* from public.credit_ledger c
          cross join lateral public._credit_split(c.meta, -(c.free_delta + c.paid_delta)) x
         where c.kind = 'charge' and c.gemini_credits is null) s
 where l.id = s.id;

create index if not exists credit_ledger_kind_time_idx on public.credit_ledger (kind, created_at)
  include (user_id, free_delta, paid_delta, gemini_credits, elevenlabs_credits, openai_credits);

-- ---- The dashboard ------------------------------------------------------------
-- Two windows, never mixed:
--   rolling  — the last p_days × 24 h: consumed, allocated, providers, top-ups
--   cycle    — each paying subscriber's own current credit month: `cycle`
create or replace function public.admin_credit_analytics(p_days int default 30)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_now  timestamptz := now();
  v_from timestamptz := v_now - make_interval(hours => p_days * 24);
  v_out  jsonb;
begin
  if not exists (select 1 from public.admins where id = auth.uid()) then
    raise exception 'admin_only' using errcode = '42501';
  end if;
  if p_days is null or p_days not in (7, 30, 90) then raise exception 'days must be 7, 30 or 90'; end if;

  with pro as (
    -- Same rule as is_pro(): paused and expired are out; cancelled counts until it ends.
    -- No expiry date = access that was granted, not a store subscription.
    select s.user_id,
           case when a.plan_phase = 'trial' then 'trial' when s.expires_at is null then 'granted' else 'paying' end as grp,
           a.free_credits, a.free_allowance, a.free_period_end
      from public.subscribers s left join public.credit_accounts a on a.user_id = s.user_id
     where s.is_active and (s.expires_at is null or s.expires_at > v_now)
  ), used as (
    select user_id, -sum(free_delta) as sub, -sum(paid_delta) as topup,
           coalesce(sum(gemini_credits), 0) as gemini, coalesce(sum(elevenlabs_credits), 0) as elevenlabs,
           coalesce(sum(openai_credits), 0) as openai
      from public.credit_ledger
     where kind = 'charge' and created_at > v_from and created_at <= v_now
     group by user_id
  ), consumed as (
    select coalesce(sum(u.sub + u.topup), 0) as total, coalesce(sum(u.topup), 0) as topup,
           coalesce(sum(u.gemini), 0) as gemini, coalesce(sum(u.elevenlabs), 0) as elevenlabs, coalesce(sum(u.openai), 0) as openai,
           coalesce(sum(u.sub + u.topup) filter (where p.grp = 'paying'), 0)  as paying,
           coalesce(sum(u.sub + u.topup) filter (where p.grp = 'trial'), 0)   as trial,
           coalesce(sum(u.sub + u.topup) filter (where p.grp = 'granted'), 0) as granted,
           coalesce(sum(u.sub + u.topup) filter (where p.grp is null), 0)     as ended
      from used u left join pro p using (user_id)
  ), grants as (
    -- `carry` is the subscriber's own leftover moved into the new month, not a new allocation.
    -- Before 6 Dec 2026 07:34:47 UTC (credits ×10) one credit was worth ten of today's.
    select g.meta->>'phase' as phase,
           (g.free_delta - coalesce((g.meta->>'carry')::numeric, 0))
             * case when g.created_at < timestamptz '2026-12-06 07:34:47+00' then 10 else 1 end as credits
      from public.credit_ledger g
     where g.kind = 'monthly_grant' and g.created_at > v_from and g.created_at <= v_now
       -- Starting a trial first opens a normal month and replaces it at once with the
       -- trial's credits. Nobody could use that month, so it isn't an allocation.
       and not (g.meta->>'phase' is distinct from 'trial' and exists (
         select 1 from public.credit_ledger t
          where t.user_id = g.user_id and t.kind = 'monthly_grant' and t.id > g.id
            and t.created_at >= g.created_at and t.created_at < g.created_at + interval '5 minutes'
            and t.meta->>'phase' = 'trial'))
  ), allocated as (
    select coalesce(sum(credits), 0) as total, count(*) as grants,
           coalesce(sum(credits) filter (where phase = 'trial'), 0) as trial
      from grants
  ), cycle as (
    -- What the month started with, less what is left of it. A month that has ended but
    -- wasn't reopened yet (the app opens it on the next use) has had no use at all.
    select p.user_id, coalesce(p.free_allowance, 1000) as allocated,
           case when p.free_period_end is null or p.free_period_end <= v_now then 0
                else greatest(coalesce(g.start, p.free_allowance) - p.free_credits, 0) end as used,
           coalesce(g.start, p.free_allowance, 1000) as start
      from pro p left join lateral (
        select l.free_delta * case when l.created_at < timestamptz '2026-12-06 07:34:47+00' then 10 else 1 end as start
          from public.credit_ledger l
         where l.user_id = p.user_id and l.kind = 'monthly_grant'
         order by l.created_at desc, l.id desc limit 1) g on true
     where p.grp = 'paying'
  ), cycle_pct as (
    select allocated, used, case when used <= 0 or start <= 0 then 0 else 100 * used / start end as pct from cycle
  ), topups as (
    select count(*) as n, coalesce(sum(paid_delta), 0) as credits from public.credit_ledger
     where kind = 'topup' and created_at > v_from and created_at <= v_now
  ), adjustments as (
    select coalesce(sum(free_delta + paid_delta), 0) as credits from public.credit_ledger
     where kind = 'adjust' and created_at > v_from and created_at <= v_now
  )
  select jsonb_build_object(
    'generated_at', v_now, 'days', p_days, 'from', v_from,
    'first_charge', (select min(created_at) from public.credit_ledger where kind = 'charge'),
    'subscribers', (select jsonb_build_object('paying', count(*) filter (where grp = 'paying'),
                      'trial', count(*) filter (where grp = 'trial'), 'granted', count(*) filter (where grp = 'granted')) from pro),
    'consumed', (select jsonb_build_object('total', round(total, 2), 'topup', round(topup, 2), 'paying', round(paying, 2),
                   'trial', round(trial, 2), 'granted', round(granted, 2), 'ended', round(ended, 2)) from consumed),
    'providers', (select jsonb_build_object('gemini', round(gemini, 2), 'elevenlabs', round(elevenlabs, 2), 'openai', round(openai, 2),
                    'other', round(greatest(total - gemini - elevenlabs - openai, 0), 2)) from consumed),
    'allocated', (select jsonb_build_object('total', round(total, 2), 'trial', round(trial, 2), 'grants', grants) from allocated),
    'topups', (select jsonb_build_object('count', n, 'credits', round(credits, 2)) from topups),
    'adjustments', (select round(credits, 2) from adjustments),
    'cycle', (select jsonb_build_object('allocated', round(coalesce(sum(allocated), 0), 2), 'used', round(coalesce(sum(used), 0), 2),
                'heavy', count(*) filter (where pct >= 80), 'active', count(*) filter (where pct >= 50 and pct < 80),
                'moderate', count(*) filter (where pct >= 20 and pct < 50), 'light', count(*) filter (where pct > 0 and pct < 20),
                'inactive', count(*) filter (where pct = 0)) from cycle_pct)
  ) into v_out;
  return v_out;
end $$;

revoke all on function public._credit_provider(text)            from public, anon, authenticated;
revoke all on function public._credit_split(jsonb, numeric)     from public, anon, authenticated;
revoke all on function public._credit_ledger_attribute()        from public, anon, authenticated;
revoke all on function public.admin_credit_analytics(int)       from public, anon;
grant execute on function public.admin_credit_analytics(int)    to authenticated;   -- checks public.admins itself

-- DOWN (manual):
--   drop function if exists public.admin_credit_analytics(int);
--   drop trigger if exists credit_ledger_attribute on public.credit_ledger;
--   drop function if exists public._credit_ledger_attribute();
--   drop function if exists public._credit_split(jsonb, numeric);
--   drop function if exists public._credit_provider(text);
--   drop index if exists public.credit_ledger_kind_time_idx;
--   alter table public.credit_ledger drop column if exists gemini_credits,
--     drop column if exists elevenlabs_credits, drop column if exists openai_credits;
