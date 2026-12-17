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
-- ============================================================================
-- MCQs — published through the existing `content` table as kind = 'mcq'.
-- Payload: { "question", "options": [4], "correctIndex": 0-3, "explanation",
--            "specialty", "topic", "image": "<public url>" (optional) }
-- MCQs are answered with instant feedback, so get_mcqs() returns the answer and
-- explanation with each question. The case feed (get_cases) no longer returns
-- MCQ rows.
-- ============================================================================

create or replace function public.get_mcqs()
returns table (id uuid, payload jsonb)
language sql stable security definer set search_path = public as $$
  select c.id, c.payload
  from public.content c
  where c.kind = 'mcq'
  order by c.created_at asc;
$$;
grant execute on function public.get_mcqs() to anon, authenticated;

create or replace function public.get_cases()
returns table (id uuid, kind text, payload jsonb)
language sql stable security definer set search_path = public as $$
  select c.id, c.kind, public.strip_answers(c.payload)
  from public.content c
  where c.kind <> 'mcq'
  order by c.created_at asc;
$$;
grant execute on function public.get_cases() to anon, authenticated;
