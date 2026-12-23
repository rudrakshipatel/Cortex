-- =============================================================================
-- 20261217000700 — cross-device profile sync + idempotent encounter start
-- STATUS: PREPARED, NOT APPLIED. Apply after 20261217000100…000600.
-- Spec: docs/production-readiness/PROFILE_SYNC.md and API_CONTRACT.md (final pass).
--
-- A. profiles
--    • version bigint: bumped by a trigger on EVERY write (old app builds' plain
--      upserts included), so new clients detect any concurrent write (CAS).
--    • no-regression backstop in the same trigger: lifetime counters / medals /
--      solved-ID sets / free-case flag can never go DOWN on the server, whoever
--      writes. Protects existing users from stale or buggy (old-build) overwrites.
--      If the backstop itself errors, the write goes through unchanged (logged
--      as a WARNING) — a save is never blocked by it.
--    • save_profile(p_state, p_expected_version): compare-and-set save
--      (invoker rights → RLS "own profile" applies).
-- B. simulator_encounters
--    • client_request_id + unique (user_id, client_request_id): a retried Start
--      returns the same encounter.
--    • sim_start_encounter(p_case, p_request_id default null) — same checks and
--      same result shape as before; starts are serialized per user (advisory lock)
--      and an untouched encounter of the same case started < 15 s ago is reused,
--      so double taps from OLD builds can't create duplicates or use the free
--      case twice either. Old calls `{p_case}` keep working (defaulted param).
--
-- Existing data: profiles get version 0; no state is rewritten by this file.
-- Encounters get client_request_id NULL. Nothing is deleted.
-- Idempotent: safe to re-run.
-- =============================================================================

-- ---- A. profiles ------------------------------------------------------------
alter table public.profiles add column if not exists version bigint not null default 0;

-- Append to the array at p_path the members of p_old it lacks (set semantics).
create or replace function public._jsonb_union_at(p_doc jsonb, p_path text[], p_old jsonb)
returns jsonb language plpgsql immutable set search_path = public as $$
declare cur jsonb := p_doc #> p_path; extra jsonb;
begin
  if p_old is null or jsonb_typeof(p_old) <> 'array' then return p_doc; end if;
  if cur is null or jsonb_typeof(cur) <> 'array' then return jsonb_set(p_doc, p_path, p_old, true); end if;
  select coalesce(jsonb_agg(e order by ord), '[]'::jsonb) into extra
    from jsonb_array_elements(p_old) with ordinality t(e, ord)
   where not (cur @> jsonb_build_array(e));
  if extra = '[]'::jsonb then return p_doc; end if;
  return jsonb_set(p_doc, p_path, cur || extra, true);
end $$;

create or replace function public._profile_no_regress(p_old jsonb, p_new jsonb)
returns jsonb language plpgsql immutable set search_path = public as $$
declare r jsonb := p_new; k text; o jsonb; n jsonb; osim jsonb;
begin
  if p_old is null or p_new is null or jsonb_typeof(p_old) <> 'object' or jsonb_typeof(p_new) <> 'object' then
    return p_new;
  end if;
  foreach k in array array['lifetimeXP','casesSolved','casesFinished','gold','silver','bronze',
                           'topThreeFinishes','highestStreak'] loop
    o := p_old -> k; n := r -> k;
    if jsonb_typeof(o) = 'number'
       and (n is null or jsonb_typeof(n) <> 'number' or (n #>> '{}')::numeric < (o #>> '{}')::numeric) then
      r := jsonb_set(r, array[k], o, true);
    end if;
  end loop;
  foreach k in array array['activeDays','solvedDailyDays','solvedCaseIDs'] loop
    r := public._jsonb_union_at(r, array[k], p_old -> k);
  end loop;
  osim := p_old -> 'sim';
  if jsonb_typeof(osim) = 'object' then
    if jsonb_typeof(r -> 'sim') is distinct from 'object' then
      r := jsonb_set(r, '{sim}', '{}'::jsonb, true);
    end if;
    r := public._jsonb_union_at(r, array['sim','solvedSimCaseIDs'], osim -> 'solvedSimCaseIDs');
    if osim -> 'freeSimCaseUsed' = 'true'::jsonb and (r #> '{sim,freeSimCaseUsed}') is distinct from 'true'::jsonb then
      r := jsonb_set(r, '{sim,freeSimCaseUsed}', 'true'::jsonb, true);
    end if;
  end if;
  return r;
end $$;

-- SECURITY DEFINER: app writes run as `authenticated`, which (deliberately) can't
-- execute the helper functions above directly.
create or replace function public._profiles_before_write()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.version := 1;
  else
    new.version := coalesce(old.version, 0) + 1;
    begin
      new.state := public._profile_no_regress(old.state, new.state);
    exception when others then
      raise warning 'profiles no-regress skipped for %: %', new.user_id, sqlerrm;
    end;
  end if;
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists profiles_before_write on public.profiles;
create trigger profiles_before_write before insert or update on public.profiles
  for each row execute function public._profiles_before_write();

create or replace function public.save_profile(p_state jsonb, p_expected_version bigint default null)
returns jsonb language plpgsql security invoker set search_path = public as $$
declare v_uid uuid := auth.uid(); v_row public.profiles; v_new public.profiles;
begin
  if v_uid is null then raise exception 'not_signed_in'; end if;
  if p_state is null or jsonb_typeof(p_state) <> 'object' or pg_column_size(p_state) > 262144 then
    raise exception 'invalid_state';
  end if;
  select * into v_row from public.profiles where user_id = v_uid for update;
  if not found then
    if coalesce(p_expected_version, 0) <> 0 then
      return jsonb_build_object('ok', false, 'conflict', true, 'version', 0, 'state', null);
    end if;
    begin
      insert into public.profiles(user_id, state) values (v_uid, p_state) returning * into v_new;
    exception when unique_violation then
      select * into v_row from public.profiles where user_id = v_uid;
      return jsonb_build_object('ok', false, 'conflict', true, 'version', v_row.version, 'state', v_row.state);
    end;
    return jsonb_build_object('ok', true, 'version', v_new.version);
  end if;
  if v_row.version is distinct from coalesce(p_expected_version, -1) then
    return jsonb_build_object('ok', false, 'conflict', true, 'version', v_row.version, 'state', v_row.state);
  end if;
  update public.profiles set state = p_state where user_id = v_uid returning * into v_new;
  if v_new.state = p_state then
    return jsonb_build_object('ok', true, 'version', v_new.version);
  end if;
  return jsonb_build_object('ok', true, 'version', v_new.version, 'adjusted', true, 'state', v_new.state);
end $$;

revoke all on function public._jsonb_union_at(jsonb, text[], jsonb) from public, anon, authenticated;
revoke all on function public._profile_no_regress(jsonb, jsonb) from public, anon, authenticated;
revoke all on function public._profiles_before_write() from public, anon, authenticated;
revoke all on function public.save_profile(jsonb, bigint) from public, anon;
grant execute on function public.save_profile(jsonb, bigint) to authenticated, service_role;

-- ---- B. idempotent encounter start ------------------------------------------
alter table public.simulator_encounters add column if not exists client_request_id uuid;
create unique index if not exists simulator_encounters_client_request_once
  on public.simulator_encounters (user_id, client_request_id) where client_request_id is not null;

-- Make Your Own Cases (2026-12-20): a player may also start a case THEY made
-- (simulator_cases.owner_id = them; never published). The column is added here
-- too (idempotent, nullable) so this file and 20261220000200_user_cases.sql
-- work in either order.
alter table public.simulator_cases
  add column if not exists owner_id uuid references auth.users(id) on delete cascade;

-- Replace the one-argument version (a second overload would make {p_case} calls ambiguous).
drop function if exists public.sim_start_encounter(uuid);

create or replace function public.sim_start_encounter(p_case uuid, p_request_id uuid default null)
 returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare v_id uuid; v_intro jsonb; v_vitals jsonb; v_is_free boolean; v_acct public.credit_accounts;
        v_uid uuid := auth.uid(); v_pro boolean; v_admin boolean; v_existing uuid;
begin
  if v_uid is null then raise exception 'not_signed_in'; end if;

  -- One start at a time per user: double taps / retries are serialized, so the
  -- checks below always see the other request's encounter.
  perform pg_advisory_xact_lock(hashtextextended('sim_start:' || v_uid::text, 0));

  -- Same request again (network retry / delayed response) → same encounter.
  if p_request_id is not null then
    select e.id, c.intro into v_existing, v_intro
      from public.simulator_encounters e join public.simulator_cases c on c.id = e.case_id
     where e.user_id = v_uid and e.client_request_id = p_request_id;
    if v_existing is not null then
      return jsonb_build_object('encounter_id', v_existing, 'intro', v_intro, 'reused', true);
    end if;
  end if;

  select intro, coalesce(truth->'vital_signs','{}'::jsonb), coalesce(is_free, false)
    into v_intro, v_vitals, v_is_free
    from public.simulator_cases where id = p_case and (is_published or owner_id = v_uid);
  if v_intro is null then raise exception 'case_not_found'; end if;

  -- Double tap (older builds send no request id): an UNTOUCHED encounter of this
  -- case started by this user in the last 15 s is returned instead of a new one.
  select e.id into v_existing
    from public.simulator_encounters e
   where e.user_id = v_uid and e.case_id = p_case and e.status = 'active'
     and e.started_at > now() - interval '15 seconds'
     and not exists (select 1 from public.simulator_encounter_events ev
                      where ev.encounter_id = e.id and ev.event_type <> 'PHASE')
   order by e.started_at desc limit 1;
  if v_existing is not null then
    if p_request_id is not null then
      update public.simulator_encounters set client_request_id = p_request_id
       where id = v_existing and client_request_id is null;
    end if;
    return jsonb_build_object('encounter_id', v_existing, 'intro', v_intro, 'reused', true);
  end if;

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

  insert into public.simulator_encounters(user_id, case_id, phase, client_request_id)
    values (v_uid, p_case, 'history', p_request_id)
    returning id into v_id;
  insert into public.simulator_patient_state(encounter_id, vitals)
    values (v_id, v_vitals);
  insert into public.simulator_encounter_events(encounter_id, event_type, interpreted_intent)
    values (v_id, 'PHASE', 'history');
  return jsonb_build_object('encounter_id', v_id, 'intro', v_intro);
end $function$;

-- Same ACL as the live function it replaces.
revoke all on function public.sim_start_encounter(uuid, uuid) from public, anon;
grant execute on function public.sim_start_encounter(uuid, uuid) to authenticated, service_role;

-- =============================================================================
-- DOWN (manual; run only after rolling the apps' expectations back — old and new
-- apps both work without these objects):
--   drop function if exists public.sim_start_encounter(uuid, uuid);
--   -- then re-create the previous one-argument sim_start_encounter(p_case uuid) from
--   -- supabase/tests/sql/00_replica_schema.sql (verbatim live body) and re-apply:
--   --   revoke all on function public.sim_start_encounter(uuid) from public, anon;
--   --   grant execute on function public.sim_start_encounter(uuid) to authenticated, service_role;
--   drop index if exists public.simulator_encounters_client_request_once;
--   alter table public.simulator_encounters drop column if exists client_request_id;
--   drop function if exists public.save_profile(jsonb, bigint);
--   drop trigger if exists profiles_before_write on public.profiles;
--   drop function if exists public._profiles_before_write();
--   drop function if exists public._profile_no_regress(jsonb, jsonb);
--   drop function if exists public._jsonb_union_at(jsonb, text[], jsonb);
--   alter table public.profiles drop column if exists version;
-- =============================================================================
