-- Moves the one free simulator case to the acute STEMI case.
-- STATUS: APPLIED to production 2026-12-26 (owner approved).
--
-- App versions up to 1.2.5 have the old free case (AFib) written into them, so the
-- server keeps accepting it for them (`free_old_apps`). Newer apps go by `is_free`
-- in get_simulator_cases, so the free case can move again without an app update.
-- A free player still gets ONE free case in all, whichever it was.

alter table public.simulator_cases add column if not exists free_old_apps boolean not null default false;
comment on column public.simulator_cases.free_old_apps is
  'Free only for app versions up to 1.2.5, which have this case hard-coded as the free one.';

update public.simulator_cases set free_old_apps = true where slug = 'MED_SIM_CV_003_AFIB_RVR';
update public.simulator_cases set is_free = true where slug = 'MED_SIM_CARDIO_008_ACUTE_STEMI';

create or replace function public.get_simulator_cases()
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
begin
  -- TEMP (testing): Simulator open to all users. Re-enable to re-gate on Pro:
  -- if not public.is_pro(auth.uid()) then raise exception 'pro_required'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', id, 'slug', slug, 'title', title,
      'difficulty', difficulty, 'est_minutes', est_minutes, 'intro', intro,
      'is_free', coalesce(is_free, false) and not free_old_apps)
      order by created_at desc)
    from public.simulator_cases where is_published), '[]'::jsonb);
end $function$;

create or replace function public.sim_start_encounter(p_case uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare v_id uuid; v_intro jsonb; v_vitals jsonb; v_is_free boolean; v_acct public.credit_accounts;
        v_uid uuid := auth.uid(); v_pro boolean; v_admin boolean;
begin
  if v_uid is null then raise exception 'not_signed_in'; end if;

  select intro, coalesce(truth->'vital_signs','{}'::jsonb), coalesce(is_free, false)
    into v_intro, v_vitals, v_is_free
    from public.simulator_cases where id = p_case and (is_published or owner_id = v_uid);
  if v_intro is null then raise exception 'case_not_found'; end if;

  v_pro   := public.is_pro(v_uid);
  v_admin := exists (select 1 from public.admins where id = v_uid);

  -- One-free-case enforcement: a non-Pro user may OPEN one free case, once.
  if v_is_free and not v_pro and not v_admin then
    if exists (select 1 from public.simulator_encounters e
                 join public.simulator_cases c on c.id = e.case_id
                where e.user_id = v_uid and (c.is_free or c.id = p_case)) then
      raise exception 'free_case_used';
    end if;
  end if;

  -- Every non-free case needs Pro while credits are off.
  if not v_is_free and not v_pro and not v_admin and not public.credits_enabled() then
    raise exception 'pro_required';
  end if;

  -- Credits on: every non-free case needs MORE than 10 credits to start.
  if public.credits_enabled() and not (v_is_free and not v_pro) and not v_admin then
    v_acct := public._credits_refresh(v_uid);
    if v_acct.free_credits + v_acct.paid_credits <= 10 then raise exception 'insufficient_credits'; end if;
  end if;

  insert into public.simulator_encounters(user_id, case_id, phase)
    values (v_uid, p_case, 'history')
    returning id into v_id;
  insert into public.simulator_patient_state(encounter_id, vitals)
    values (v_id, v_vitals);
  insert into public.simulator_encounter_events(encounter_id, event_type, interpreted_intent)
    values (v_id, 'PHASE', 'history');
  return jsonb_build_object('encounter_id', v_id, 'intro', v_intro);
end $function$;
