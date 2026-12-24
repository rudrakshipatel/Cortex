-- =============================================================================
-- Curion — Make Your Own Cases (2026-12-20)
--
-- Pro players generate their own simulator cases from a symptom or a diagnosis.
-- A generated case is a normal row in public.simulator_cases (same intro / truth /
-- rubric shape, so the AI patient, investigations, scoring and debrief work
-- unchanged) with owner_id = the player and is_published = false, so it NEVER
-- shows in the official list (get_simulator_cases only returns published cases).
-- public.user_cases is the player's "My cases" list: one row per generation
-- (writing → ready / failed). Clients have no table access at all: they read
-- through get_my_user_cases() (which never returns the hidden diagnosis) and
-- write only through the user-case edge function (service role).
--
-- ADDITIVE ONLY. Existing rows, functions and the live apps are unaffected:
--   • two nullable columns on simulator_cases (NULL for every existing case)
--   • sim_start_encounter: same checks; the case lookup ALSO accepts a case the
--     caller owns (published cases behave exactly as before)
--   • new table, RPCs and a private storage bucket for uploaded PDFs
--
-- STATUS: APPLIED to production 2026-12-24 (owner approved).
-- =============================================================================

-- ---- Cases: owner + per-case timer -------------------------------------------
alter table public.simulator_cases
  add column if not exists owner_id uuid references auth.users(id) on delete cascade,
  add column if not exists countdown_minutes integer;

do $$ begin
  alter table public.simulator_cases add constraint simulator_cases_countdown_range
    check (countdown_minutes is null or countdown_minutes between 6 and 20);
exception when duplicate_object then null; end $$;

create index if not exists simulator_cases_owner_idx
  on public.simulator_cases (owner_id) where owner_id is not null;

-- ---- My cases ----------------------------------------------------------------
create table if not exists public.user_cases (
  id                uuid primary key default gen_random_uuid(),
  user_id           uuid not null references auth.users(id) on delete cascade,
  status            text not null default 'generating' check (status in ('generating', 'ready', 'failed')),
  stage             text,                                   -- progress step shown on the loading screen
  mode              text not null check (mode in ('symptom', 'diagnosis')),
  topic             text not null check (char_length(topic) between 2 and 120),   -- short label (presentation or diagnosis)
  brief             text check (char_length(brief) <= 400),                    -- the player's own description
  difficulty_choice text not null check (difficulty_choice in ('medical_student', 'intern', 'resident', 'random')),
  difficulty        text,                                   -- the level actually used (Random resolved)
  language          text not null default 'english' check (language in ('english')),
  minutes           integer not null default 15 check (minutes between 6 and 20),
  source            text not null check (source in ('library', 'pdf')),
  pdf_name          text,
  diagnosis         text,                                   -- SERVER-ONLY (never returned to the app)
  work              jsonb not null default '{}'::jsonb,     -- SERVER-ONLY: step-by-step generation state
  case_id           uuid references public.simulator_cases(id) on delete set null,
  error_code        text,
  error_message     text,
  credits_used      numeric(10, 2) not null default 0,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
alter table public.user_cases add column if not exists brief text check (char_length(brief) <= 400);
create index if not exists user_cases_user_idx on public.user_cases (user_id, created_at desc);

alter table public.user_cases enable row level security;
-- No policies: clients can't read or write the table directly.
revoke all on public.user_cases from anon, authenticated;

-- A generation that never finished (the function was stopped) counts as failed
-- after 15 minutes — it was never charged.
create or replace function public._user_case_status(p_status text, p_updated timestamptz)
returns text language sql stable as $$
  select case when p_status = 'generating' and p_updated < now() - interval '15 minutes'
              then 'failed' else p_status end
$$;

-- The player's own cases, newest first. Never includes the diagnosis / truth / rubric.
create or replace function public.get_my_user_cases()
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not_signed_in'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', u.id,
      'status', public._user_case_status(u.status, u.updated_at),
      'stage', u.stage,
      'mode', u.mode,
      'topic', u.topic,
      'brief', u.brief,
      'difficulty_choice', u.difficulty_choice,
      'difficulty', u.difficulty,
      'language', u.language,
      'minutes', u.minutes,
      'source', u.source,
      'pdf_name', u.pdf_name,
      'error_code', case when public._user_case_status(u.status, u.updated_at) = 'failed'
                         then coalesce(u.error_code, 'stopped') end,
      'error_message', u.error_message,
      'credits_used', u.credits_used,
      'created_at', u.created_at,
      'case', case when c.id is null then null else jsonb_build_object(
        'id', c.id, 'slug', c.slug, 'title', c.title, 'difficulty', c.difficulty,
        'est_minutes', c.est_minutes, 'intro', c.intro) end
    ) order by u.created_at desc)
    from public.user_cases u
    left join public.simulator_cases c on c.id = u.case_id and c.owner_id = v_uid
    where u.user_id = v_uid), '[]'::jsonb);
end $$;
revoke all on function public.get_my_user_cases() from public, anon;
grant execute on function public.get_my_user_cases() to authenticated, service_role;

-- Delete one of the player's cases (and the case itself, with its play history).
create or replace function public.delete_user_case(p_id uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_case uuid;
begin
  if v_uid is null then raise exception 'not_signed_in'; end if;
  delete from public.user_cases where id = p_id and user_id = v_uid returning case_id into v_case;
  if not found then return jsonb_build_object('deleted', false); end if;
  if v_case is not null then
    delete from public.simulator_cases where id = v_case and owner_id = v_uid;
  end if;
  return jsonb_build_object('deleted', true);
end $$;
revoke all on function public.delete_user_case(uuid) from public, anon;
grant execute on function public.delete_user_case(uuid) to authenticated, service_role;

-- Gate for a NEW generation (service role, from the user-case function):
-- Pro (or admin) only; with credits on, more than 10 credits, like starting a case.
create or replace function public.user_case_gate(p_user uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.credit_accounts; v_pro boolean := public.is_pro(p_user);
        v_admin boolean := exists (select 1 from public.admins where id = p_user);
begin
  if not v_pro and not v_admin then
    return jsonb_build_object('allowed', false, 'charge', false, 'is_pro', false, 'pro_required', true);
  end if;
  if not public.credits_enabled() then
    return jsonb_build_object('allowed', true, 'charge', false, 'is_pro', v_pro, 'disabled', true);
  end if;
  a := public._credits_refresh(p_user);
  return jsonb_build_object('allowed', (a.free_credits + a.paid_credits) > 10 or v_admin, 'charge', true,
                            'is_pro', v_pro, 'balance', round(a.free_credits + a.paid_credits, 2));
end $$;
revoke all on function public.user_case_gate(uuid) from public, anon, authenticated;
grant execute on function public.user_case_gate(uuid) to service_role;

-- The Curion Case Studio library (studio.curion.health): the default Gemini File
-- Search store and the indexed Harrison volumes. Read-only, service role only.
create or replace function public.user_case_library()
returns jsonb
language plpgsql stable security definer set search_path = public, studio as $$
begin
  return jsonb_build_object(
    'store_name', (select store_name from studio.file_search_stores where is_default limit 1),
    'harrison_ids', coalesce((
      select jsonb_agg(distinct i.document_id)
        from studio.document_search_indexes i
        join studio.medical_documents d on d.id = i.document_id
        join studio.knowledge_sources s on s.id = d.source_id
       where i.status = 'active' and s.source_type::text = 'textbook'
         and (s.title ~* 'harrison' or d.title ~* 'harrison')), '[]'::jsonb),
    'guideline_count', (
      select count(*) from studio.document_search_indexes i
        join studio.medical_documents d on d.id = i.document_id
        join studio.knowledge_sources s on s.id = d.source_id
       where i.status = 'active' and s.source_type::text = 'guideline'));
end $$;
revoke all on function public.user_case_library() from public, anon, authenticated;
grant execute on function public.user_case_library() to service_role;

-- ---- Starting a case: also the caller's own cases ------------------------------
-- Rewrites whichever sim_start_encounter is live (the one-argument version today,
-- or the two-argument one from 20261217000700 if that was applied first) with ONE
-- change: `and is_published` → `and (is_published or owner_id = v_uid)`.
do $$
declare v_def text; v_fn regprocedure;
begin
  for v_fn in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
               where n.nspname = 'public' and p.proname = 'sim_start_encounter' loop
    v_def := pg_get_functiondef(v_fn);
    if position('owner_id = v_uid' in v_def) = 0 then
      v_def := replace(v_def, 'where id = p_case and is_published;',
                              'where id = p_case and (is_published or owner_id = v_uid);');
      if position('owner_id = v_uid' in v_def) = 0 then
        raise exception 'sim_start_encounter: case lookup not found, not changed';
      end if;
      execute v_def;
    end if;
  end loop;
end $$;

-- ---- Uploaded guideline PDFs (deleted as soon as the case is written) ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('user-case-pdfs', 'user-case-pdfs', false, 15728640, array['application/pdf'])
on conflict (id) do update set public = false, file_size_limit = 15728640,
                               allowed_mime_types = array['application/pdf'];

-- A player may upload only into their own folder (<user id>/…), and remove it.
drop policy if exists "players upload own case pdfs" on storage.objects;
create policy "players upload own case pdfs" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'user-case-pdfs' and (storage.foldername(name))[1] = (select auth.uid())::text);
drop policy if exists "players remove own case pdfs" on storage.objects;
create policy "players remove own case pdfs" on storage.objects
  for delete to authenticated
  using (bucket_id = 'user-case-pdfs' and (storage.foldername(name))[1] = (select auth.uid())::text);

notify pgrst, 'reload schema';

-- ---- DOWN (manual rollback) ------------------------------------------------------
-- Restore sim_start_encounter's lookup: replace `(is_published or owner_id = v_uid)`
-- with `is_published` in its definition (same do-block as above, reversed), then:
-- drop policy if exists "players remove own case pdfs" on storage.objects;
-- drop policy if exists "players upload own case pdfs" on storage.objects;
-- (empty, then) delete from storage.buckets where id = 'user-case-pdfs';
-- drop function if exists public.user_case_library();
-- drop function if exists public.user_case_gate(uuid);
-- drop function if exists public.delete_user_case(uuid);
-- drop function if exists public.get_my_user_cases();
-- drop function if exists public._user_case_status(text, timestamptz);
-- drop table if exists public.user_cases;
-- delete from public.simulator_cases where owner_id is not null;
-- alter table public.simulator_cases drop constraint if exists simulator_cases_countdown_range;
-- alter table public.simulator_cases drop column if exists countdown_minutes, drop column if exists owner_id;
