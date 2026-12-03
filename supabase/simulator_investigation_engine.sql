-- ===========================================================================
-- Cortex — Investigation Result Engine (additive migration)
-- ---------------------------------------------------------------------------
-- Each simulator case may now provide two free-text server-only fields:
--   • scenario    — the full clinical scenario / ground-truth narrative
--   • guidelines  — the clinical guideline text the case is built on
--
-- When a player orders an investigation that the case did NOT explicitly author
-- in truth.investigations, the Investigation Result Engine infers a concise,
-- clinically realistic result from `scenario` + `guidelines` (Gemini, server-
-- side). Authored results still win; this only fills the gaps, so authors no
-- longer have to pre-write a result for every possible test.
--
-- Both columns live on simulator_cases, which already has NO public read policy
-- (only admins manage it; players see intro metadata via get_simulator_cases()),
-- so the ground-truth scenario never reaches the client.
--
-- Safe to run multiple times. Run in the Supabase SQL editor (or via migration).
-- ===========================================================================

alter table public.simulator_cases add column if not exists scenario   text;
alter table public.simulator_cases add column if not exists guidelines text;

notify pgrst, 'reload schema';
