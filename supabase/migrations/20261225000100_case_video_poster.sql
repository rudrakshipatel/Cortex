-- =============================================================================
-- 20261225000100 — The still picture of a lecture video
-- STATUS: APPLIED to production 2026-12-25 (owner approved).
--
-- Additive only: one optional column. Lectures open on an empty page, so the debrief
-- shows a later moment of the video (the page with the patient's details) until Play is
-- pressed. poster_seconds is that moment; null = the apps use their usual one (9 s).
-- No existing row, policy or function is changed.
-- =============================================================================

alter table public.simulator_case_videos
  add column if not exists poster_seconds numeric(6,1)
  check (poster_seconds is null or poster_seconds >= 0);

-- DOWN
-- alter table public.simulator_case_videos drop column if exists poster_seconds;
