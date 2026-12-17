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
-- ===========================================================================
-- Cortex — Simulation Engine schema (additive)
-- ---------------------------------------------------------------------------
-- Run AFTER simulator.sql. Adds the central Patient State store, a full event
-- payload column, and model-call telemetry. Does NOT touch the existing case
-- system or the earlier simulator RPCs.
-- ===========================================================================

-- 1. Central Patient State — the single source of truth, stored as one JSON blob
--    per encounter. Written only by the server-side engine (service role); each
--    owner may read their own via the existing RLS on simulator_patient_state.
alter table public.simulator_patient_state
  add column if not exists state jsonb not null default '{}'::jsonb;

-- 2. Full event payload for the complete event log (evaluation reads this).
--    We keep event_type + score_delta as top-level columns for cheap querying,
--    and store the whole SimEvent object in `payload`.
alter table public.simulator_encounter_events
  add column if not exists payload jsonb;

-- 3. Model-call telemetry (cost / latency / role), for evaluation + ops.
create table if not exists public.simulator_model_calls (
  id           uuid primary key default gen_random_uuid(),
  encounter_id uuid not null references public.simulator_encounters(id) on delete cascade,
  log          jsonb not null default '{}'::jsonb,
  created_at   timestamptz not null default now()
);
alter table public.simulator_model_calls enable row level security;

-- Owners can read their own encounter's model-call log; only the service-role
-- engine writes here (no client insert/update/delete policy).
drop policy if exists "own model calls" on public.simulator_model_calls;
create policy "own model calls" on public.simulator_model_calls
  for select to authenticated using (
    exists (
      select 1 from public.simulator_encounters e
      where e.id = simulator_model_calls.encounter_id and e.user_id = auth.uid()
    )
  );

create index if not exists simulator_model_calls_encounter_idx
  on public.simulator_model_calls (encounter_id, created_at);

-- 4. Performance records — deterministic scores per finished encounter, for
--    longitudinal weakness tracking + personalising future cases. `user_id` and
--    `case_id` are filled from the encounter by a trigger, so the engine only
--    supplies the encounter id + scores.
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

drop trigger if exists sim_perf_fill_owner on public.simulator_performance;
create trigger sim_perf_fill_owner before insert on public.simulator_performance
  for each row execute function public.sim_perf_fill_owner();

-- Owners read their own performance history; only the service-role engine writes.
drop policy if exists "own performance" on public.simulator_performance;
create policy "own performance" on public.simulator_performance
  for select to authenticated using (user_id = auth.uid());

create index if not exists simulator_performance_user_idx
  on public.simulator_performance (user_id, created_at);

notify pgrst, 'reload schema';
