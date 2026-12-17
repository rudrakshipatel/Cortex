-- =============================================================================
-- 20261217000200 — Optimistic concurrency for patient state + idempotent debrief
-- STATUS: PREPARED, NOT APPLIED.
--
-- What this changes:
--   • simulator_patient_state: NEW column version bigint not null default 0
--       (metadata-only add in PG ≥ 11; existing rows read as version 0; state untouched)
--   • simulator_encounters: NEW nullable columns debrief_status, debrief_started_at,
--       debrief_report, debrief_error (existing rows: all NULL = "legacy, unknown")
--   • simulator_performance: NEW unique index on encounter_id
--       (fails if duplicate encounter_ids exist; check first: select encounter_id
--        from public.simulator_performance group by 1 having count(*) > 1)
--   • NEW functions (service_role only): sim_save_state, sim_debrief_claim, sim_debrief_finish
-- No existing data is modified or deleted.
-- =============================================================================

alter table public.simulator_patient_state
  add column if not exists version bigint not null default 0;

-- Compare-and-swap save. Returns the new version, or NULL when another request
-- saved first (stale write → caller rejects with 409 state_conflict).
create or replace function public.sim_save_state(p_encounter uuid, p_state jsonb, p_expected_version bigint)
returns bigint language plpgsql security definer set search_path = public as $$
declare v bigint;
begin
  update public.simulator_patient_state
     set state = p_state, updated_at = now(), version = version + 1
   where encounter_id = p_encounter and version = p_expected_version
  returning version into v;
  if found then return v; end if;
  if not exists (select 1 from public.simulator_patient_state where encounter_id = p_encounter) then
    insert into public.simulator_patient_state (encounter_id, state, version)
      values (p_encounter, p_state, 1)
      on conflict (encounter_id) do nothing;
    if found then return 1; end if;
  end if;
  return null;
end $$;

alter table public.simulator_encounters
  add column if not exists debrief_status     text,
  add column if not exists debrief_started_at timestamptz,
  add column if not exists debrief_report     jsonb,
  add column if not exists debrief_error      text;
do $$ begin
  alter table public.simulator_encounters
    add constraint simulator_encounters_debrief_status_chk
    check (debrief_status is null or debrief_status in ('processing', 'complete', 'partial', 'failed'));
exception when duplicate_object then null; end $$;

-- Atomically decide who generates the debrief.
--   p_mode 'end'      → claims when no debrief exists yet (or the last one failed / went stale);
--                       a stored complete/partial report is returned instead of re-running.
--   p_mode 'complete' → (finish a partial debrief) also claims when status = 'partial'.
-- Returns {claimed, status, report, previous}.
create or replace function public.sim_debrief_claim(p_encounter uuid, p_mode text default 'end',
                                                    p_stale_seconds int default 150)
returns jsonb language plpgsql security definer set search_path = public as $$
declare e record;
begin
  select debrief_status, debrief_started_at, debrief_report into e
    from public.simulator_encounters where id = p_encounter for update;
  if not found then return jsonb_build_object('claimed', false, 'status', 'missing'); end if;

  if e.debrief_status = 'processing'
     and e.debrief_started_at > now() - make_interval(secs => p_stale_seconds) then
    return jsonb_build_object('claimed', false, 'status', 'processing');
  end if;
  if e.debrief_status = 'complete'
     or (e.debrief_status = 'partial' and p_mode <> 'complete') then
    return jsonb_build_object('claimed', false, 'status', e.debrief_status, 'report', e.debrief_report);
  end if;

  update public.simulator_encounters
     set debrief_status = 'processing', debrief_started_at = now(), debrief_error = null
   where id = p_encounter;
  return jsonb_build_object('claimed', true, 'status', 'processing',
                            'previous', e.debrief_status, 'report', e.debrief_report);
end $$;

create or replace function public.sim_debrief_finish(p_encounter uuid, p_status text,
                                                     p_report jsonb default null, p_error text default null)
returns void language sql security definer set search_path = public as $$
  update public.simulator_encounters
     set debrief_status = p_status,
         debrief_report = coalesce(p_report, debrief_report),
         debrief_error  = left(p_error, 500)
   where id = p_encounter;
$$;

create unique index if not exists simulator_performance_encounter_once
  on public.simulator_performance (encounter_id);

revoke all on function public.sim_save_state(uuid, jsonb, bigint)        from public, anon, authenticated;
revoke all on function public.sim_debrief_claim(uuid, text, int)         from public, anon, authenticated;
revoke all on function public.sim_debrief_finish(uuid, text, jsonb, text) from public, anon, authenticated;
grant execute on function public.sim_save_state(uuid, jsonb, bigint)        to service_role;
grant execute on function public.sim_debrief_claim(uuid, text, int)         to service_role;
grant execute on function public.sim_debrief_finish(uuid, text, jsonb, text) to service_role;

-- ---- DOWN (manual) ------------------------------------------------------------
-- drop index    if exists public.simulator_performance_encounter_once;
-- drop function if exists public.sim_debrief_finish(uuid, text, jsonb, text);
-- drop function if exists public.sim_debrief_claim(uuid, text, int);
-- alter table public.simulator_encounters drop constraint if exists simulator_encounters_debrief_status_chk,
--   drop column if exists debrief_error, drop column if exists debrief_report,
--   drop column if exists debrief_started_at, drop column if exists debrief_status;
-- drop function if exists public.sim_save_state(uuid, jsonb, bigint);
-- alter table public.simulator_patient_state drop column if exists version;
