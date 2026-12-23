-- =============================================================================
-- 20261220000100 — AMC exam mode (stations, Australian guideline library,
--                  attempts, marking results)
-- STATUS: APPLIED to production 2026-12-20 with the owner's explicit approval (migration amc_exam_mode).
--
-- Everything here is ADDITIVE and kept apart from the normal simulator:
--   • amc_stations          — AMC OSCE stations (2-min reading + exactly 8 min of
--                             timed tasks). Never mixed with simulator_cases.
--   • amc_guidelines        — the Australian / AMC guideline LIBRARY. Separate
--                             table + private bucket; the normal simulator (US
--                             guidelines) never reads it, and AMC stations never
--                             use the simulator's guidelines.
--   • amc_task_types        — tasks the admin adds with "+" (name + 3 settings).
--   • amc_attempts / amc_attempt_lines — a player's station attempts, every line
--                             said, stored under the task it was said in, and the
--                             AMC-style result (key steps, domains 0–7, global 1–7).
--   • Storage: amc-guidelines (private), amc-notes (private, the admin's photos of
--     the relevant notes), amc-station-images (public read: the real X-ray / ECG
--     the admin supplies for "explain investigation" tasks).
--
-- Gating: exam mode is Pro only (no free station). Pro players then use credits
-- exactly like the simulator (sim_start_encounter / credits_gate): more than 10
-- credits to start when credits are on, the weekly limit when they are off.
-- Admins may always open any station (including drafts, for test-play).
--
-- Idempotent: safe to re-run. Nothing existing is modified or deleted.
-- =============================================================================

-- ---- Guideline library (Australian / AMC only) ------------------------------
create table if not exists public.amc_guidelines (
  id           uuid primary key default gen_random_uuid(),
  title        text not null,
  discipline   text,                                   -- optional tag for filtering
  storage_path text,                                   -- a PDF: object path in bucket amc-guidelines
  url          text,                                   -- or a LINK the generator reads (fetched at generation)
  bytes        int,
  created_at   timestamptz not null default now(),
  constraint amc_guideline_source check ((storage_path is not null) <> (url is not null)),
  constraint amc_guideline_url check (url is null or url ~* '^https?://')
);
alter table public.amc_guidelines enable row level security;
drop policy if exists "admin manage amc guidelines" on public.amc_guidelines;
create policy "admin manage amc guidelines" on public.amc_guidelines
  for all to authenticated
  using (exists (select 1 from public.admins a where a.id = auth.uid()))
  with check (exists (select 1 from public.admins a where a.id = auth.uid()));

-- ---- Admin-added task types ("+" in the task bar) ----------------------------
create table if not exists public.amc_task_types (
  id          uuid primary key default gen_random_uuid(),
  key         text unique not null,                    -- e.g. "custom_mmse"
  label       text not null,                           -- e.g. "Cognitive assessment"
  talks_to    text not null check (talks_to in ('patient', 'examiner')),
  who_answers text not null check (who_answers in ('patient', 'patient_scripted', 'examiner', 'nobody')),
  on_screen   text not null check (on_screen in ('patient', 'examiner', 'image')),
  created_at  timestamptz not null default now()
);
alter table public.amc_task_types enable row level security;
drop policy if exists "admin manage amc task types" on public.amc_task_types;
create policy "admin manage amc task types" on public.amc_task_types
  for all to authenticated
  using (exists (select 1 from public.admins a where a.id = auth.uid()))
  with check (exists (select 1 from public.admins a where a.id = auth.uid()));

-- ---- Stations ------------------------------------------------------------------
-- tasks     : ordered [{ key, type, label, seconds, instruction, talks_to,
--               who_answers, on_screen, image_url? }]  — total MUST be 480 s.
--             who_answers: patient | patient_scripted (scripted reactions only) |
--                          examiner (only the finding asked) | nobody (recorded only)
-- candidate : what the candidate reads in the 2-minute reading time
--             { setting, stem, tasks: [string] }  (task lines incl. their minutes)
-- patient   : simulated-patient script (server-only)
-- examiner  : findings item by item, dx/ddx, aim, expectations (server-only)
-- marking   : key steps + domains with station-specific descriptions (server-only)
-- sources   : what the station was written from { scenario, note_images, guideline_ids }
create table if not exists public.amc_stations (
  id              uuid primary key default gen_random_uuid(),
  slug            text unique not null,
  title           text not null,                       -- vague scenario title, never the diagnosis
  discipline      text not null check (discipline in
                    ('medicine', 'surgery', 'womens_health', 'paediatrics', 'mental_health')),
  main_focus      text not null check (main_focus in
                    ('history_taking', 'examination', 'diagnostic_formulation', 'management_counselling')),
  reading_seconds int  not null default 120,
  tasks           jsonb not null default '[]'::jsonb,
  candidate       jsonb not null default '{}'::jsonb,
  patient         jsonb not null default '{}'::jsonb,
  examiner        jsonb not null default '{}'::jsonb,
  marking         jsonb not null default '{}'::jsonb,
  sources         jsonb not null default '{}'::jsonb,
  is_published    boolean not null default false,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
alter table public.amc_stations enable row level security;
drop policy if exists "admin manage amc stations" on public.amc_stations;
create policy "admin manage amc stations" on public.amc_stations
  for all to authenticated
  using (exists (select 1 from public.admins a where a.id = auth.uid()))
  with check (exists (select 1 from public.admins a where a.id = auth.uid()));

-- Exactly 8 minutes of tasks, every task at least 1 minute.
create or replace function public._amc_station_check()
returns trigger language plpgsql set search_path = public as $$
declare v_total int := 0; t jsonb;
begin
  if jsonb_typeof(new.tasks) <> 'array' or jsonb_array_length(new.tasks) = 0 then
    raise exception 'amc_station_needs_tasks';
  end if;
  for t in select * from jsonb_array_elements(new.tasks) loop
    if coalesce((t->>'seconds')::int, 0) < 60 then raise exception 'amc_task_too_short'; end if;
    if coalesce(t->>'who_answers', '') not in ('patient', 'patient_scripted', 'examiner', 'nobody') then raise exception 'amc_task_bad_who_answers'; end if;
    if coalesce(t->>'talks_to', '') not in ('patient', 'examiner') then raise exception 'amc_task_bad_talks_to'; end if;
    if coalesce(t->>'on_screen', '') not in ('patient', 'examiner', 'image') then raise exception 'amc_task_bad_on_screen'; end if;
    v_total := v_total + (t->>'seconds')::int;
  end loop;
  if v_total <> 480 then raise exception 'amc_station_must_be_8_minutes'; end if;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists amc_station_check on public.amc_stations;
create trigger amc_station_check before insert or update on public.amc_stations
  for each row execute function public._amc_station_check();

-- ---- Attempts ------------------------------------------------------------------
create table if not exists public.amc_attempts (
  id                uuid primary key default gen_random_uuid(),
  user_id           uuid not null references auth.users(id) on delete cascade,
  station_id        uuid not null references public.amc_stations(id) on delete cascade,
  status            text not null default 'active',     -- active | marking | completed | abandoned
  started_at        timestamptz not null default now(),
  ended_at          timestamptz,
  client_request_id text,
  result            jsonb,                               -- the AMC-style marked result
  global_rating     int,                                 -- 1–7
  passed            boolean,
  mark_error        text
);
alter table public.amc_attempts enable row level security;
drop policy if exists "own amc attempts" on public.amc_attempts;
create policy "own amc attempts" on public.amc_attempts
  for select to authenticated using (user_id = auth.uid());
create index if not exists idx_amc_attempts_user on public.amc_attempts(user_id, started_at desc);
create unique index if not exists amc_attempts_request_once
  on public.amc_attempts(user_id, client_request_id) where client_request_id is not null;

-- Every line said in an attempt, under the task it belongs to. Written only by the
-- amc-station edge function (service role).
create table if not exists public.amc_attempt_lines (
  id          bigint generated always as identity primary key,
  attempt_id  uuid not null references public.amc_attempts(id) on delete cascade,
  task_index  int  not null,
  speaker     text not null check (speaker in ('candidate', 'patient', 'examiner')),
  text        text not null,
  at_second   int,                                     -- seconds into the task when said
  typed       boolean not null default false,
  created_at  timestamptz not null default now()
);
alter table public.amc_attempt_lines enable row level security;
drop policy if exists "own amc attempt lines" on public.amc_attempt_lines;
create policy "own amc attempt lines" on public.amc_attempt_lines
  for select to authenticated using (
    exists (select 1 from public.amc_attempts a where a.id = attempt_id and a.user_id = auth.uid()));
create index if not exists idx_amc_lines_attempt on public.amc_attempt_lines(attempt_id, id);

-- ---- RPCs (client surface) ----------------------------------------------------

-- Stations the player may see — client-safe fields ONLY (never the patient
-- script, examiner findings or mark sheet). Admins also get drafts (test-play).
create or replace function public.get_amc_stations()
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_admin boolean := exists (select 1 from public.admins a where a.id = auth.uid());
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', s.id, 'slug', s.slug, 'title', s.title,
      'discipline', s.discipline, 'main_focus', s.main_focus,
      'reading_seconds', s.reading_seconds,
      'tasks', s.tasks, 'candidate', s.candidate,
      'patient', jsonb_build_object('name', s.patient->'name', 'age', s.patient->'age',
                                    'sex', s.patient->'sex', 'avatar', s.patient->'avatar'),
      'is_published', s.is_published)
      order by s.created_at desc)
    from public.amc_stations s
    where s.is_published or v_admin), '[]'::jsonb);
end $$;
revoke all on function public.get_amc_stations() from public, anon;
grant execute on function public.get_amc_stations() to authenticated;

-- Start an attempt. Exam mode is PRO ONLY (no free station). With AI credits on,
-- credits are checked exactly like sim_start_encounter. A retried start with the
-- same request id returns the same attempt.
create or replace function public.amc_start_attempt(p_station uuid, p_request_id text default null)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_uid uuid := auth.uid(); v_id uuid; v_pub boolean;
        v_pro boolean; v_admin boolean; v_acct public.credit_accounts;
begin
  if v_uid is null then raise exception 'not_signed_in'; end if;
  if p_request_id is not null then
    select id into v_id from public.amc_attempts where user_id = v_uid and client_request_id = p_request_id;
    if v_id is not null then return jsonb_build_object('attempt_id', v_id); end if;
  end if;

  select is_published into v_pub from public.amc_stations where id = p_station;
  v_admin := exists (select 1 from public.admins where id = v_uid);
  if v_pub is null or (not v_pub and not v_admin) then raise exception 'case_not_found'; end if;
  v_pro := public.is_pro(v_uid);

  if not v_pro and not v_admin then raise exception 'pro_required'; end if;
  if public.credits_enabled() and not v_admin then
    v_acct := public._credits_refresh(v_uid);
    if v_acct.free_credits + v_acct.paid_credits <= 10 then raise exception 'insufficient_credits'; end if;
  end if;

  insert into public.amc_attempts(user_id, station_id, client_request_id)
    values (v_uid, p_station, p_request_id)
    returning id into v_id;
  return jsonb_build_object('attempt_id', v_id);
end $$;
revoke all on function public.amc_start_attempt(uuid, text) from public, anon;
grant execute on function public.amc_start_attempt(uuid, text) to authenticated;

-- The player's AMC progress (kept apart from normal-mode progress): every
-- attempt with its station and result, newest first.
create or replace function public.get_my_amc_attempts()
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', a.id, 'station_id', a.station_id, 'status', a.status,
      'started_at', a.started_at, 'ended_at', a.ended_at,
      'global_rating', a.global_rating, 'passed', a.passed, 'result', a.result,
      'station_title', s.title, 'discipline', s.discipline, 'main_focus', s.main_focus)
      order by a.started_at desc), '[]'::jsonb)
  from public.amc_attempts a join public.amc_stations s on s.id = a.station_id
  where a.user_id = auth.uid() and a.status <> 'abandoned';
$$;
revoke all on function public.get_my_amc_attempts() from public, anon;
grant execute on function public.get_my_amc_attempts() to authenticated;

-- Average Curion global rating per station (completed, marked attempts) — the
-- "Curion average" bar on the results card. Aggregates only, no user data.
create or replace function public.get_amc_station_averages()
returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(station_id, jsonb_build_object('avg', avg_rating, 'n', n)), '{}'::jsonb)
  from (select station_id, round(avg(global_rating)::numeric, 1) as avg_rating, count(*) as n
          from public.amc_attempts where status = 'completed' and global_rating is not null
         group by station_id) t;
$$;
revoke all on function public.get_amc_station_averages() from public, anon;
grant execute on function public.get_amc_station_averages() to authenticated;

-- ---- Server RPC (service role): credit gate for AMC stations -----------------
-- Pro only (pro_required for anyone else, admins excepted); otherwise the same
-- credit rules as credits_gate, keyed on AMC stations/attempts.
create or replace function public.amc_credits_gate(p_user uuid, p_station uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare a public.credit_accounts; v_pro boolean := public.is_pro(p_user);
        v_admin boolean := exists (select 1 from public.admins where id = p_user);
begin
  if not v_pro and not v_admin then
    return jsonb_build_object('allowed', false, 'charge', false, 'is_pro', false, 'pro_required', true, 'balance', null);
  end if;
  if not public.credits_enabled() then
    return jsonb_build_object('allowed', true, 'charge', false, 'is_pro', v_pro, 'balance', null, 'disabled', true);
  end if;
  a := public._credits_refresh(p_user);
  if exists (select 1 from public.amc_attempts t
              where t.user_id = p_user and t.station_id = p_station and t.started_at > now() - interval '24 hours') then
    return jsonb_build_object('allowed', true, 'charge', true, 'is_pro', v_pro,
                              'balance', round(a.free_credits + a.paid_credits, 2), 'in_case', true);
  end if;
  return jsonb_build_object('allowed', (a.free_credits + a.paid_credits) > 0, 'charge', true,
                            'is_pro', v_pro, 'balance', round(a.free_credits + a.paid_credits, 2));
end $$;
revoke all on function public.amc_credits_gate(uuid, uuid) from public, anon, authenticated;
grant execute on function public.amc_credits_gate(uuid, uuid) to service_role;

-- ---- Storage -------------------------------------------------------------------
insert into storage.buckets (id, name, public) values ('amc-guidelines', 'amc-guidelines', false)
  on conflict (id) do update set public = false;
insert into storage.buckets (id, name, public) values ('amc-notes', 'amc-notes', false)
  on conflict (id) do update set public = false;
insert into storage.buckets (id, name, public) values ('amc-station-images', 'amc-station-images', true)
  on conflict (id) do update set public = true;

drop policy if exists "admins manage amc private files" on storage.objects;
create policy "admins manage amc private files" on storage.objects
  for all to authenticated
  using (bucket_id in ('amc-guidelines', 'amc-notes', 'amc-station-images')
         and exists (select 1 from public.admins a where a.id = auth.uid()))
  with check (bucket_id in ('amc-guidelines', 'amc-notes', 'amc-station-images')
              and exists (select 1 from public.admins a where a.id = auth.uid()));

drop policy if exists "amc station images are public" on storage.objects;
create policy "amc station images are public" on storage.objects
  for select using (bucket_id = 'amc-station-images');

notify pgrst, 'reload schema';

-- ---- DOWN (manual rollback) ------------------------------------------------------
-- drop function if exists public.amc_credits_gate(uuid, uuid);
-- drop function if exists public.get_amc_station_averages();
-- drop function if exists public.get_my_amc_attempts();
-- drop function if exists public.amc_start_attempt(uuid, text);
-- drop function if exists public.get_amc_stations();
-- drop table if exists public.amc_attempt_lines;
-- drop table if exists public.amc_attempts;
-- drop trigger if exists amc_station_check on public.amc_stations;
-- drop function if exists public._amc_station_check();
-- drop table if exists public.amc_stations;
-- drop table if exists public.amc_task_types;
-- drop table if exists public.amc_guidelines;
-- drop policy if exists "amc station images are public" on storage.objects;
-- drop policy if exists "admins manage amc private files" on storage.objects;
-- (buckets amc-guidelines / amc-notes / amc-station-images: empty, then delete in the dashboard)
