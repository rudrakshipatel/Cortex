-- =============================================================================
-- Curion — AMC exam mode: the free station + the Insights learning plan.
--
-- 1. amc_stations.is_free — the one AMC station a free player may open. The
--    migraine station (AMC_MED_HEADACHE_MIGRAINE_01) is free to begin with.
--    A free player gets ONE free case in the whole app: the free simulator case
--    OR the free AMC station, whichever they open first (opening uses it up,
--    exactly like the simulator). Pro players are unaffected.
-- 2. get_amc_stations()  — also returns is_free (identical otherwise).
-- 3. amc_start_attempt() — non-Pro may start a free station once, if they have
--    never opened the free simulator case or a free AMC station; no credits.
-- 4. amc_credits_gate()  — non-Pro on their free station: allowed, not charged,
--    flagged `free` (the voice token refuses `free`: the free case is typing only).
-- 5. amc_insights        — one row per player: the cached AI learning plan and
--    which marked attempts it was built from. Server (service role) only.
--
-- Nothing existing is dropped. The simulator's own functions are untouched.
-- =============================================================================

-- ---- 1. Free station ----------------------------------------------------------
alter table public.amc_stations add column if not exists is_free boolean not null default false;
update public.amc_stations set is_free = true where slug = 'AMC_MED_HEADACHE_MIGRAINE_01';

-- ---- 2. Station list (adds is_free) --------------------------------------------
create or replace function public.get_amc_stations()
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_admin boolean := exists (select 1 from public.admins a where a.id = auth.uid());
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', s.id, 'slug', s.slug, 'title', s.title,
      'discipline', s.discipline, 'main_focus', s.main_focus,
      'reading_seconds', s.reading_seconds,
      'tasks', s.tasks, 'candidate', s.candidate,
      'patient', jsonb_build_object('name', s.patient->'name', 'age', s.patient->'age',
                                    'sex', s.patient->'sex', 'avatar', s.patient->'avatar',
                                    'cast', s.patient->'cast'),
      'domains', coalesce((select jsonb_agg(d->'key')
                             from jsonb_array_elements(
                               case when jsonb_typeof(s.marking->'domains') = 'array'
                                    then s.marking->'domains' else '[]'::jsonb end) d
                            where jsonb_typeof(d->'key') = 'string'), '[]'::jsonb),
      'is_free', s.is_free,
      'is_published', s.is_published)
      order by s.created_at desc)
    from public.amc_stations s
    where s.is_published or v_admin), '[]'::jsonb);
end $$;
revoke all on function public.get_amc_stations() from public, anon;
grant execute on function public.get_amc_stations() to authenticated;

-- ---- 3. Starting an attempt ------------------------------------------------------
create or replace function public.amc_start_attempt(p_station uuid, p_request_id text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_id uuid; v_pub boolean; v_free boolean;
        v_pro boolean; v_admin boolean; v_acct public.credit_accounts;
begin
  if v_uid is null then raise exception 'not_signed_in'; end if;
  if p_request_id is not null then
    select id into v_id from public.amc_attempts where user_id = v_uid and client_request_id = p_request_id;
    if v_id is not null then return jsonb_build_object('attempt_id', v_id); end if;
  end if;

  select is_published, coalesce(is_free, false) into v_pub, v_free from public.amc_stations where id = p_station;
  v_admin := exists (select 1 from public.admins where id = v_uid);
  if v_pub is null or (not v_pub and not v_admin) then raise exception 'case_not_found'; end if;
  v_pro := public.is_pro(v_uid);

  if not v_pro and not v_admin then
    if not v_free then raise exception 'pro_required'; end if;
    -- One free case in the whole app: the free simulator case OR a free AMC station.
    if exists (select 1 from public.amc_attempts t join public.amc_stations s on s.id = t.station_id
                where t.user_id = v_uid and s.is_free)
       or exists (select 1 from public.simulator_encounters e join public.simulator_cases c on c.id = e.case_id
                   where e.user_id = v_uid and coalesce(c.is_free, false)) then
      raise exception 'free_case_used';
    end if;
  end if;

  -- Credits on: everyone but a free player on their free station needs > 10 credits.
  if public.credits_enabled() and not v_admin and not (v_free and not v_pro) then
    v_acct := public._credits_refresh(v_uid);
    if v_acct.free_credits + v_acct.paid_credits <= 10 then raise exception 'insufficient_credits'; end if;
  end if;

  insert into public.amc_attempts(user_id, station_id, client_request_id)
    values (v_uid, p_station, p_request_id)
    returning id into v_id;
  return jsonb_build_object('attempt_id', v_id);
end $$;
revoke all on function public.amc_start_attempt(uuid, text) from public, anon;
grant execute on function public.amc_start_attempt(uuid, text) to authenticated;

-- ---- 4. Credit gate ----------------------------------------------------------------
create or replace function public.amc_credits_gate(p_user uuid, p_station uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.credit_accounts; v_pro boolean := public.is_pro(p_user);
        v_admin boolean := exists (select 1 from public.admins where id = p_user);
begin
  if not v_pro and not v_admin then
    -- A free player inside their free station: allowed and never charged.
    if exists (select 1 from public.amc_stations s where s.id = p_station and s.is_free)
       and exists (select 1 from public.amc_attempts t where t.user_id = p_user and t.station_id = p_station) then
      return jsonb_build_object('allowed', true, 'charge', false, 'is_pro', false, 'free', true, 'balance', null);
    end if;
    return jsonb_build_object('allowed', false, 'charge', false, 'is_pro', false, 'pro_required', true, 'balance', null);
  end if;
  if not public.credits_enabled() then
    return jsonb_build_object('allowed', true, 'charge', false, 'is_pro', v_pro, 'balance', null, 'disabled', true);
  end if;
  a := public._credits_refresh(p_user);
  if exists (select 1 from public.amc_attempts t
              where t.user_id = p_user and t.station_id = p_station and t.started_at > now() - interval '24 hours') then
    return jsonb_build_object('allowed', true, 'charge', true, 'is_pro', v_pro,
                              'balance', round(a.free_credits + a.paid_credits, 2), 'in_case', true);
  end if;
  return jsonb_build_object('allowed', (a.free_credits + a.paid_credits) > 0, 'charge', true,
                            'is_pro', v_pro, 'balance', round(a.free_credits + a.paid_credits, 2));
end $$;
revoke all on function public.amc_credits_gate(uuid, uuid) from public, anon, authenticated;
grant execute on function public.amc_credits_gate(uuid, uuid) to service_role;

-- ---- 5. Cached learning plan ------------------------------------------------------
create table if not exists public.amc_insights (
  user_id      uuid primary key references auth.users(id) on delete cascade,
  basis        text not null default '',        -- the marked attempts the plan was built from
  status       text not null default 'empty',   -- empty | pending | ready | failed
  plan         jsonb,
  started_at   timestamptz,
  generated_at timestamptz,
  error        text,
  updated_at   timestamptz not null default now()
);
alter table public.amc_insights enable row level security;
-- No client policies: only the amc-insights function (service role) reads or writes it.
revoke all on table public.amc_insights from anon, authenticated;

notify pgrst, 'reload schema';

-- ---- DOWN (manual rollback) ----------------------------------------------------------
-- drop table if exists public.amc_insights;
-- Re-apply 20261223000100_amc_station_domains.sql (get_amc_stations) and the
-- amc_start_attempt / amc_credits_gate bodies from 20261220000100_amc_exam_mode.sql.
-- alter table public.amc_stations drop column if exists is_free;
