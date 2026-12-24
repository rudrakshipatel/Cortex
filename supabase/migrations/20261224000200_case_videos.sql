-- =============================================================================
-- 20261224000200 — Lecture videos for simulator cases
-- STATUS: APPLIED to production 2026-12-24 (owner approved).
--
-- Additive only. No existing table, function or policy is changed.
--   • NEW table simulator_case_videos — which simulator case has a lecture video and
--     where its MP4 is stored (the file itself is in the video storage, not here).
--     Kept apart from simulator_cases so that re-saving a case never touches its
--     video, and the case list players download doesn't mention it.
--   • Admins can read it (the red/green dot in Curion Admin). Nobody writes to it
--     directly: only the case-video function does, with the service role.
--     Players get a video only through that function, after finishing the case.
-- Rollback: see the DOWN block at the end.
-- =============================================================================

create table if not exists public.simulator_case_videos (
  case_id          uuid primary key references public.simulator_cases(id) on delete cascade,
  object_key       text not null,
  bytes            bigint not null check (bytes > 0),
  duration_seconds integer check (duration_seconds is null or duration_seconds > 0),
  updated_at       timestamptz not null default now()
);

alter table public.simulator_case_videos enable row level security;
revoke all on public.simulator_case_videos from anon, authenticated;
grant select on public.simulator_case_videos to authenticated;
grant select, insert, update, delete on public.simulator_case_videos to service_role;

drop policy if exists "admins read case videos" on public.simulator_case_videos;
create policy "admins read case videos" on public.simulator_case_videos
  for select to authenticated
  using (exists (select 1 from public.admins a where a.id = (select auth.uid())));

-- DOWN
-- drop table if exists public.simulator_case_videos;
