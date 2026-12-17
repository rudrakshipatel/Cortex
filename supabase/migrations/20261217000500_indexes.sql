-- =============================================================================
-- 20261217000500 — Missing indexes (checked against pg_indexes on 2026-12-17)
-- STATUS: PREPARED, NOT APPLIED. Additive only.
--
--   simulator_encounters (user_id, case_id, started_at)
--       credits_gate (every sim turn) and sim_start_encounter filter on
--       user_id + case_id (+ started_at). Today only (user_id) is indexed.
--   simulator_encounters (case_id)
--       FK to simulator_cases (ON DELETE CASCADE) — unindexed FK per the advisor.
--   promo_redemptions (user_id)
--       PK is (code, user_id); per-user lookups and the auth.users FK cascade
--       can't use it.
--   broadcasts (created_by)
--       Unindexed FK to auth.users (advisor).
-- These tables are small, so plain CREATE INDEX is quick; CONCURRENTLY is
-- unnecessary (and can't run inside a migration transaction).
-- Deliberately NOT added: anything without a query that needs it.
-- =============================================================================

create index if not exists simulator_encounters_user_case_started_idx
  on public.simulator_encounters (user_id, case_id, started_at desc);
create index if not exists simulator_encounters_case_idx
  on public.simulator_encounters (case_id);
create index if not exists promo_redemptions_user_idx
  on public.promo_redemptions (user_id);
create index if not exists broadcasts_created_by_idx
  on public.broadcasts (created_by);

-- DOWN: drop index if exists public.simulator_encounters_user_case_started_idx,
--       public.simulator_encounters_case_idx, public.promo_redemptions_user_idx,
--       public.broadcasts_created_by_idx;
