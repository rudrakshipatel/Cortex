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
-- Cortex — Simulator Cases module (Pro-only AI voice-patient simulation)
-- ---------------------------------------------------------------------------
-- Additive migration. Does NOT touch the existing content / get_cases /
-- grade_case system. Run AFTER setup_all.sql in the Supabase SQL editor.
--
-- Design invariants (see the architecture proposal):
--   • Ground truth (findings, results, correct diagnosis, rubric) never has a
--     public read policy — it leaves only through security-definer RPCs, one
--     gated step at a time.
--   • Pro is enforced server-side via public.is_pro(), sourced from the
--     `subscribers` table (written only by the RevenueCat webhook).
--   • Encounters/events/state are owner-only (RLS on auth.uid()).
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- 0. Server-side Pro state (the missing piece today: Pro was client-only)
-- ---------------------------------------------------------------------------
create table if not exists public.subscribers (
  user_id        uuid primary key references auth.users(id) on delete cascade,
  entitlement    text        not null default 'pro',
  is_active      boolean     not null default false,
  expires_at     timestamptz,                 -- null = no expiry (e.g. promo/lifetime)
  rc_app_user_id text,                         -- RevenueCat App User ID (== auth uid once iOS logs in)
  updated_at     timestamptz not null default now()
);
alter table public.subscribers enable row level security;

drop policy if exists "own subscription read" on public.subscribers;
create policy "own subscription read" on public.subscribers
  for select to authenticated using (user_id = auth.uid());
-- No client insert/update/delete policy: only the service-role webhook writes here.

-- Server-side Pro check used by every gated RPC / edge function.
create or replace function public.is_pro(p_uid uuid)
returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.subscribers s
    where s.user_id = p_uid
      and s.is_active
      and (s.expires_at is null or s.expires_at > now())
  );
$$;

-- ---------------------------------------------------------------------------
-- 1. Simulator cases (admin-authored ground truth; NO public read)
-- ---------------------------------------------------------------------------
--   intro  : SAFE-to-ship metadata — patient card, chief complaint, personality,
--            and the option MENUS (exam systems, investigation choices,
--            diagnosis options, treatment options) WITHOUT correctness flags.
--   truth  : server-only — history facts (for tool resolution), exam findings,
--            investigation results, vitals, correct diagnosis/treatment.
--   rubric : server-only — scoring weights (required history domains, indicated
--            & critical investigations, appropriate/harmful treatments, etc.).
create table if not exists public.simulator_cases (
  id           uuid primary key default gen_random_uuid(),
  slug         text unique not null,
  title        text not null,
  difficulty   text not null default 'Resident',
  est_minutes  int  not null default 12,
  intro        jsonb not null default '{}'::jsonb,
  truth        jsonb not null default '{}'::jsonb,
  rubric       jsonb not null default '{}'::jsonb,
  is_published boolean not null default false,
  -- The single designated FREE case non-Pro users may play (once). Server-side
  -- gating keys off this so old / tampered clients can't bypass the limit.
  is_free      boolean not null default false,
  created_at   timestamptz not null default now()
);
alter table public.simulator_cases add column if not exists is_free boolean not null default false;
alter table public.simulator_cases enable row level security;

-- Admins (existing table) manage cases. No SELECT policy for regular users —
-- the client only ever sees intro metadata via get_simulator_cases().
drop policy if exists "admin manage simulator cases" on public.simulator_cases;
create policy "admin manage simulator cases" on public.simulator_cases
  for all to authenticated
  using (exists (select 1 from public.admins a where a.id = auth.uid()))
  with check (exists (select 1 from public.admins a where a.id = auth.uid()));

-- ---------------------------------------------------------------------------
-- 2. Encounters, event log, patient state (owner-only)
-- ---------------------------------------------------------------------------
create table if not exists public.simulator_encounters (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users(id) on delete cascade,
  case_id    uuid not null references public.simulator_cases(id) on delete cascade,
  status     text not null default 'active',   -- active | completed | abandoned
  phase      text not null default 'intro',    -- intro|history|exam|investigations|diagnosis|treatment|debrief
  started_at timestamptz not null default now(),
  ended_at   timestamptz,
  score      jsonb,
  debrief    text
);
alter table public.simulator_encounters enable row level security;

drop policy if exists "own encounters" on public.simulator_encounters;
create policy "own encounters" on public.simulator_encounters
  for select to authenticated using (user_id = auth.uid());
-- Writes happen through security-definer RPCs / service role, not direct DML.

create table if not exists public.simulator_encounter_events (
  id                bigint generated always as identity primary key,
  encounter_id      uuid not null references public.simulator_encounters(id) on delete cascade,
  ts                timestamptz not null default now(),
  event_type        text not null,             -- USER_SPOKEN | TOOL | EXAM | INVESTIGATION | DIAGNOSIS | TREATMENT | PHASE
  user_input        text,
  interpreted_intent text,
  tool_called       text,
  tool_result       text,
  score_delta       numeric not null default 0
);
alter table public.simulator_encounter_events enable row level security;

drop policy if exists "own events" on public.simulator_encounter_events;
create policy "own events" on public.simulator_encounter_events
  for select to authenticated using (
    exists (select 1 from public.simulator_encounters e
            where e.id = encounter_id and e.user_id = auth.uid()));

create table if not exists public.simulator_patient_state (
  encounter_id uuid primary key references public.simulator_encounters(id) on delete cascade,
  vitals       jsonb not null default '{}'::jsonb,
  stage        text  not null default 'baseline',
  updated_at   timestamptz not null default now()
);
alter table public.simulator_patient_state enable row level security;

drop policy if exists "own patient state" on public.simulator_patient_state;
create policy "own patient state" on public.simulator_patient_state
  for select to authenticated using (
    exists (select 1 from public.simulator_encounters e
            where e.id = encounter_id and e.user_id = auth.uid()));

create index if not exists idx_sim_events_encounter on public.simulator_encounter_events(encounter_id);
create index if not exists idx_sim_encounters_user on public.simulator_encounters(user_id);

-- ---------------------------------------------------------------------------
-- 3. RPCs — the gated surface the client is allowed to call
-- ---------------------------------------------------------------------------

-- Guard helper: raise unless the caller owns the encounter and it's active.
create or replace function public._sim_owned_case(p_encounter uuid)
returns uuid
language plpgsql stable security definer set search_path = public as $$
declare v_case uuid;
begin
  select case_id into v_case from public.simulator_encounters
    where id = p_encounter and user_id = auth.uid();
  if v_case is null then raise exception 'not_your_encounter'; end if;
  return v_case;
end $$;

-- List published cases a Pro user may play — INTRO metadata only.
create or replace function public.get_simulator_cases()
returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  -- TEMP (testing): Simulator open to all users. Re-enable to re-gate on Pro:
  -- if not public.is_pro(auth.uid()) then raise exception 'pro_required'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', id, 'slug', slug, 'title', title,
      'difficulty', difficulty, 'est_minutes', est_minutes, 'intro', intro)
      order by created_at desc)
    from public.simulator_cases where is_published), '[]'::jsonb);
end $$;

-- Start (or resume) an encounter. Pro-gated. Returns the encounter id + intro.
create or replace function public.sim_start_encounter(p_case uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_intro jsonb; v_vitals jsonb; v_is_free boolean;
begin
  -- TEMP (testing): the broad Pro gate on ALL cases is still open to all users:
  -- if not public.is_pro(auth.uid()) then raise exception 'pro_required'; end if;
  select intro, coalesce(truth->'vital_signs','{}'::jsonb), coalesce(is_free, false)
    into v_intro, v_vitals, v_is_free
    from public.simulator_cases where id = p_case and is_published;
  if v_intro is null then raise exception 'case_not_found'; end if;

  -- Server-side one-free-case enforcement (old / tampered clients can't bypass):
  -- a non-Pro user may OPEN the ONE free case only once (any earlier encounter uses it up).
  -- Pro users are unrestricted; non-free cases are unchanged here.
  if v_is_free and not public.is_pro(auth.uid()) then
    if exists (
      select 1 from public.simulator_encounters e
      where e.user_id = auth.uid() and e.case_id = p_case
    ) then
      raise exception 'free_case_used';
    end if;
  end if;

  insert into public.simulator_encounters(user_id, case_id, phase)
    values (auth.uid(), p_case, 'history')
    returning id into v_id;
  insert into public.simulator_patient_state(encounter_id, vitals)
    values (v_id, v_vitals);
  insert into public.simulator_encounter_events(encounter_id, event_type, interpreted_intent)
    values (v_id, 'PHASE', 'history');
  return jsonb_build_object('encounter_id', v_id, 'intro', v_intro);
end $$;

-- Advance the recorded phase (client-driven navigation).
create or replace function public.sim_set_phase(p_encounter uuid, p_phase text)
returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._sim_owned_case(p_encounter);
  update public.simulator_encounters set phase = p_phase where id = p_encounter;
  insert into public.simulator_encounter_events(encounter_id, event_type, interpreted_intent)
    values (p_encounter, 'PHASE', p_phase);
end $$;

-- Perform an examination — returns predetermined findings for one system, logs it.
create or replace function public.sim_perform_exam(p_encounter uuid, p_system text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_case uuid; v_find jsonb; v_delta numeric := 0; v_rubric jsonb;
begin
  v_case := public._sim_owned_case(p_encounter);
  select truth->'physical_exam'->p_system, rubric
    into v_find, v_rubric
    from public.simulator_cases where id = v_case;
  v_find := coalesce(v_find, '"No significant abnormality detected."'::jsonb);
  -- +credit for a rubric-indicated exam, else 0 (irrelevant exams neither help nor score).
  if (v_rubric->'exam'->'indicated') ? p_system then v_delta := 2; end if;
  insert into public.simulator_encounter_events(encounter_id, event_type, interpreted_intent, tool_called, tool_result, score_delta)
    values (p_encounter, 'EXAM', p_system, 'perform_physical_examination', v_find::text, v_delta);
  return jsonb_build_object('system', p_system, 'findings', v_find);
end $$;

-- Order an investigation — returns the predetermined result (no diagnosis leak), logs + scores.
create or replace function public.sim_order_investigation(p_encounter uuid, p_key text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_case uuid; v_res jsonb; v_delta numeric := 0; v_rubric jsonb;
begin
  v_case := public._sim_owned_case(p_encounter);
  select truth->'investigations'->p_key, rubric
    into v_res, v_rubric
    from public.simulator_cases where id = v_case;
  v_res := coalesce(v_res, '"Result within normal limits."'::jsonb);
  if (v_rubric->'investigations'->'indicated') ? p_key then v_delta := 3;
  elsif (v_rubric->'investigations'->'unnecessary') ? p_key then v_delta := -1; end if;
  insert into public.simulator_encounter_events(encounter_id, event_type, interpreted_intent, tool_called, tool_result, score_delta)
    values (p_encounter, 'INVESTIGATION', p_key, 'order_investigation', v_res::text, v_delta);
  return jsonb_build_object('key', p_key, 'result', v_res);
end $$;

-- Submit diagnosis — records the choice; returns whether correct (options were shown from intro).
create or replace function public.sim_submit_diagnosis(p_encounter uuid, p_choice text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_case uuid; v_correct text; v_ok boolean;
begin
  v_case := public._sim_owned_case(p_encounter);
  select truth->>'diagnosis' into v_correct from public.simulator_cases where id = v_case;
  v_ok := (lower(trim(p_choice)) = lower(trim(coalesce(v_correct,''))));
  insert into public.simulator_encounter_events(encounter_id, event_type, interpreted_intent, tool_result, score_delta)
    values (p_encounter, 'DIAGNOSIS', p_choice, case when v_ok then 'correct' else 'incorrect' end, case when v_ok then 25 else 0 end);
  return jsonb_build_object('correct', v_ok);
end $$;

-- Submit treatment — records the choice; returns correctness + whether harmful.
create or replace function public.sim_submit_treatment(p_encounter uuid, p_choice text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_case uuid; v_rubric jsonb; v_ok boolean; v_harm boolean; v_delta numeric;
begin
  v_case := public._sim_owned_case(p_encounter);
  select rubric into v_rubric from public.simulator_cases where id = v_case;
  v_ok   := (v_rubric->'treatment'->'appropriate') ? p_choice;
  v_harm := (v_rubric->'treatment'->'harmful') ? p_choice;
  v_delta := case when v_ok then 20 when v_harm then -10 else 0 end;
  insert into public.simulator_encounter_events(encounter_id, event_type, interpreted_intent, tool_result, score_delta)
    values (p_encounter, 'TREATMENT', p_choice,
            case when v_ok then 'appropriate' when v_harm then 'harmful' else 'suboptimal' end, v_delta);
  return jsonb_build_object('appropriate', v_ok, 'harmful', v_harm);
end $$;

-- Deterministic grader — pure function of the event log + rubric. No LLM.
create or replace function public.grade_simulator_encounter(p_encounter uuid)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_case uuid; v_rubric jsonb; v_score jsonb;
  hx_req int; hx_hit int; inv_ind int; inv_hit int; dx_ok boolean; tx_ok boolean;
  pct_hx int; pct_inv int; pct_dx int; pct_tx int; pct_ex int; overall int;
begin
  v_case := public._sim_owned_case(p_encounter);
  select rubric into v_rubric from public.simulator_cases where id = v_case;

  -- History: fraction of required domains elicited via logged tool calls.
  hx_req := coalesce(jsonb_array_length(v_rubric->'history'->'required'), 0);
  select count(distinct interpreted_intent) into hx_hit
    from public.simulator_encounter_events
    where encounter_id = p_encounter and event_type = 'TOOL'
      and interpreted_intent in (select jsonb_array_elements_text(v_rubric->'history'->'required'));
  pct_hx := case when hx_req = 0 then 100 else round(100.0 * least(hx_hit, hx_req) / hx_req) end;

  -- Investigations: fraction of indicated tests ordered.
  inv_ind := coalesce(jsonb_array_length(v_rubric->'investigations'->'indicated'), 0);
  select count(distinct interpreted_intent) into inv_hit
    from public.simulator_encounter_events
    where encounter_id = p_encounter and event_type = 'INVESTIGATION'
      and interpreted_intent in (select jsonb_array_elements_text(v_rubric->'investigations'->'indicated'));
  pct_inv := case when inv_ind = 0 then 100 else round(100.0 * least(inv_hit, inv_ind) / inv_ind) end;

  -- Examination: did they do at least the indicated systems.
  select case when coalesce(jsonb_array_length(v_rubric->'exam'->'indicated'),0) = 0 then 100
    else round(100.0 * least((
      select count(distinct interpreted_intent) from public.simulator_encounter_events
      where encounter_id = p_encounter and event_type='EXAM'
        and interpreted_intent in (select jsonb_array_elements_text(v_rubric->'exam'->'indicated'))
    ), jsonb_array_length(v_rubric->'exam'->'indicated')) / jsonb_array_length(v_rubric->'exam'->'indicated')) end
    into pct_ex;

  dx_ok := exists (select 1 from public.simulator_encounter_events
                   where encounter_id = p_encounter and event_type='DIAGNOSIS' and tool_result='correct');
  tx_ok := exists (select 1 from public.simulator_encounter_events
                   where encounter_id = p_encounter and event_type='TREATMENT' and tool_result='appropriate');
  pct_dx := case when dx_ok then 100 else 0 end;
  pct_tx := case when tx_ok then 100 else 0 end;

  overall := round((pct_hx + pct_ex + pct_inv + pct_dx + pct_tx) / 5.0);

  v_score := jsonb_build_object(
    'overall', overall,
    'history', pct_hx, 'examination', pct_ex,
    'investigations', pct_inv, 'diagnosis', pct_dx, 'treatment', pct_tx);

  update public.simulator_encounters
    set score = v_score, status = 'completed', ended_at = now(), phase = 'debrief'
    where id = p_encounter;
  return v_score;
end $$;

-- ---------------------------------------------------------------------------
-- 4. Seed case — SIM_001, Sarah Wilson, acute coronary syndrome (ACS)
--    (menus carry NO correctness flags; correctness lives in truth/rubric)
-- ---------------------------------------------------------------------------
insert into public.simulator_cases (slug, title, difficulty, est_minutes, is_published, intro, truth, rubric)
values (
 'SIM_001', 'Chest Pain in the Morning', 'Resident', 12, true,
 -- intro (safe to ship)
 '{
   "patient": {"name":"Sarah Wilson","age":45,"sex":"female","avatar":"case-img-1"},
   "chief_complaint":"I''ve been having chest pain.",
   "personality":{"anxiety":"moderate","cooperation":"high","talkativeness":"low","health_literacy":"low","language":"english"},
   "menus":{
     "exam":["General","Cardiovascular","Respiratory","Abdominal","Neurological"],
     "investigations":["ECG","Troponin","CBC","Chest X-ray","Echocardiogram","D-dimer"],
     "diagnosis":["Acute Coronary Syndrome","Pericarditis","Gastro-oesophageal reflux","Musculoskeletal chest pain"],
     "treatment":["Aspirin + urgent PCI activation","Observation only","Antibiotics","Proton-pump inhibitor alone"]
   }
 }'::jsonb,
 -- truth (server-only ground truth)
 '{
   "history":{
     "onset":"It started this morning, about three hours ago.",
     "location":"It''s right in the middle of my chest.",
     "character":"A heavy, pressing feeling.",
     "radiation":"Sometimes it goes into my left arm.",
     "severity":"About seven out of ten.",
     "timing":"It''s been there pretty constantly since it started.",
     "aggravating":"It felt worse when I walked to the kitchen.",
     "relieving":"Sitting still helps a little, but it doesn''t go away."
   },
   "associated_symptoms":"I''ve been sweating a lot and feel a bit sick.",
   "past_medical_history":"I have high blood pressure and high cholesterol.",
   "medications":"I take a little white tablet for my blood pressure, doctor — I don''t know the name.",
   "allergies":"No allergies that I know of.",
   "family_history":"My father had a heart attack at 52.",
   "social_history":{"smoking":"I smoke about ten cigarettes a day.","alcohol":"Just socially.","occupation":"I''m a school teacher."},
   "vital_signs":{"HR":"104 bpm","BP":"148/92 mmHg","RR":"18","SpO2":"96% RA","Temp":"37.0°C"},
   "physical_exam":{
     "General":"Anxious, diaphoretic, alert and oriented.",
     "Cardiovascular":"HR 104 regular, BP 148/92, S4 present, no murmur, no raised JVP.",
     "Respiratory":"Chest clear, no crackles, normal expansion.",
     "Abdominal":"Soft, non-tender, no organomegaly.",
     "Neurological":"Grossly intact, no focal deficit."
   },
   "investigations":{
     "ECG":"ST-segment elevation in leads II, III and aVF with reciprocal changes.",
     "Troponin":"Troponin I: 2.4 ng/mL (markedly elevated).",
     "CBC":"Haemoglobin, white cells and platelets within normal limits.",
     "Chest X-ray":"Clear lung fields, normal cardiac silhouette, no widened mediastinum.",
     "Echocardiogram":"Regional wall-motion abnormality of the inferior wall.",
     "D-dimer":"Within normal limits."
   },
   "diagnosis":"Acute Coronary Syndrome",
   "differentials":["Pericarditis","Gastro-oesophageal reflux","Musculoskeletal chest pain","Pulmonary embolism"]
 }'::jsonb,
 -- rubric (server-only scoring)
 '{
   "history":{"required":["onset","location","character","radiation","severity","associated_symptoms","past_medical_history","medications","family_history","social_history"]},
   "exam":{"indicated":["General","Cardiovascular"]},
   "investigations":{"indicated":["ECG","Troponin"],"critical":["ECG"],"unnecessary":["D-dimer","Echocardiogram"]},
   "treatment":{"appropriate":["Aspirin + urgent PCI activation"],"harmful":["Antibiotics","Observation only"]}
 }'::jsonb
)
on conflict (slug) do nothing;

notify pgrst, 'reload schema';
