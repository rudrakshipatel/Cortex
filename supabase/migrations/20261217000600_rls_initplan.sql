-- =============================================================================
-- 20261217000600 — RLS performance: evaluate auth.uid() once per query
-- STATUS: PREPARED, NOT APPLIED.
--
-- Rewrites the 11 policies flagged by the Supabase advisor (auth_rls_initplan)
-- from `auth.uid()` to `(select auth.uid())`. ALTER POLICY keeps each policy's
-- name, command (SELECT/ALL), roles (authenticated) and permissive mode; only the
-- expressions change, and they are logically identical — the sub-select is just
-- evaluated once per statement instead of once per row. No policy is added,
-- dropped, widened or narrowed. Verified locally by tests/sql/rls_test.sql.
-- =============================================================================

alter policy "self admin read" on public.admins
  using (id = (select auth.uid()));

alter policy "admin write content" on public.content
  using      (exists (select 1 from public.admins a where a.id = (select auth.uid())))
  with check (exists (select 1 from public.admins a where a.id = (select auth.uid())));

alter policy "own credits read" on public.credit_accounts
  using (user_id = (select auth.uid()));

alter policy "own ledger read" on public.credit_ledger
  using (user_id = (select auth.uid()));

alter policy "own profile" on public.profiles
  using      (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));

alter policy "admin manage simulator cases" on public.simulator_cases
  using      (exists (select 1 from public.admins a where a.id = (select auth.uid())))
  with check (exists (select 1 from public.admins a where a.id = (select auth.uid())));

alter policy "own events" on public.simulator_encounter_events
  using (exists (select 1 from public.simulator_encounters e
                  where e.id = simulator_encounter_events.encounter_id and e.user_id = (select auth.uid())));

alter policy "own encounters" on public.simulator_encounters
  using (user_id = (select auth.uid()));

alter policy "own model calls" on public.simulator_model_calls
  using (exists (select 1 from public.simulator_encounters e
                  where e.id = simulator_model_calls.encounter_id and e.user_id = (select auth.uid())));

alter policy "own patient state" on public.simulator_patient_state
  using (exists (select 1 from public.simulator_encounters e
                  where e.id = simulator_patient_state.encounter_id and e.user_id = (select auth.uid())));

alter policy "own subscription read" on public.subscribers
  using (user_id = (select auth.uid()));

-- DOWN: re-run the same ALTER POLICY statements with plain auth.uid().
