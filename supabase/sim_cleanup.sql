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
-- Curion — simulator clean-up (applied 13 Dec 2026, user-approved)
--
-- 1. Remove the old step-by-step simulator RPCs. The simulator-turn edge
--    function does all of this now (actions: investigate / examine / diagnose /
--    treat / end) and saves into simulator_encounter_events +
--    simulator_patient_state. No app version calls these any more.
--    (_sim_owned_case and sim_set_phase stay: sim_set_phase is still used.)
-- 2. Create simulator_performance, which simulator-turn already writes to at the
--    end of every case (the insert was failing because the table never existed).
--    Same definition as simulator_engine.sql §4.
-- =============================================================================

drop function if exists public.sim_order_investigation(uuid, text);
drop function if exists public.sim_perform_exam(uuid, text);
drop function if exists public.sim_submit_diagnosis(uuid, text);
drop function if exists public.sim_submit_treatment(uuid, text);
drop function if exists public.grade_simulator_encounter(uuid);

create table if not exists public.simulator_performance (
  id              uuid primary key default gen_random_uuid(),
  encounter_id    uuid not null references public.simulator_encounters(id) on delete cascade,
  user_id         uuid references auth.users(id) on delete cascade,
  case_id         uuid,
  overall_score   int  not null default 0,
  category_scores jsonb not null default '{}'::jsonb,
  detail          jsonb not null default '{}'::jsonb,
  created_at      timestamptz not null default now()
);
alter table public.simulator_performance enable row level security;

-- Fill user_id + case_id from the parent encounter on insert.
create or replace function public.sim_perf_fill_owner()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  select e.user_id, e.case_id into new.user_id, new.case_id
  from public.simulator_encounters e where e.id = new.encounter_id;
  return new;
end $$;
revoke execute on function public.sim_perf_fill_owner() from public, anon, authenticated;

drop trigger if exists sim_perf_fill_owner on public.simulator_performance;
create trigger sim_perf_fill_owner before insert on public.simulator_performance
  for each row execute function public.sim_perf_fill_owner();

-- Owners read their own history; only the service-role engine writes.
drop policy if exists "own performance" on public.simulator_performance;
create policy "own performance" on public.simulator_performance
  for select to authenticated using (user_id = (select auth.uid()));

create index if not exists simulator_performance_user_idx
  on public.simulator_performance (user_id, created_at);
create index if not exists simulator_performance_encounter_idx
  on public.simulator_performance (encounter_id);
