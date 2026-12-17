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
-- =============================================================================
-- Curion — security hardening (audit 2026-12-09)
--
-- Safe to re-run. Changes NO tables, columns or data. It only:
--   1. adds the missing server-side Pro check to sim_start_encounter
--   2. stops submit_score from writing under another signed-in user's id
--   3. removes the public's ability to call internal / unused functions
--   4. removes a redundant "anyone may insert" policy on devices
--   5. pins search_path on the five functions that lacked it
--   6. puts a size + file-type limit on the case-images bucket
--
-- Every app path that is used today keeps working (checked against the iOS app,
-- the Flutter app, the Admin app, the website and every edge function).
-- =============================================================================

begin;

-- -----------------------------------------------------------------------------
-- 1. Pro gate on starting a simulator case (was client-side only)
--
-- Before: with AI credits switched off (production today), any signed-in free
-- user could call sim_start_encounter for ANY published case and then use the
-- full simulator through simulator-turn / simulator-voice at our AI cost.
-- After: non-Pro users may only open the free case (once, as before). Both apps
-- already show the paywall when they get `pro_required`.
-- When credits are switched on, the existing credit check below still applies.
-- Admins may always open any case (for testing).
-- -----------------------------------------------------------------------------
create or replace function public.sim_start_encounter(p_case uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $function$
declare v_id uuid; v_intro jsonb; v_vitals jsonb; v_is_free boolean; v_acct public.credit_accounts;
        v_uid uuid := auth.uid(); v_pro boolean; v_admin boolean;
begin
  if v_uid is null then raise exception 'not_signed_in'; end if;

  select intro, coalesce(truth->'vital_signs','{}'::jsonb), coalesce(is_free, false)
    into v_intro, v_vitals, v_is_free
    from public.simulator_cases where id = p_case and is_published;
  if v_intro is null then raise exception 'case_not_found'; end if;

  v_pro   := public.is_pro(v_uid);
  v_admin := exists (select 1 from public.admins where id = v_uid);

  -- One-free-case enforcement: a non-Pro user may OPEN the free case only once.
  if v_is_free and not v_pro and not v_admin then
    if exists (select 1 from public.simulator_encounters e
                where e.user_id = v_uid and e.case_id = p_case) then
      raise exception 'free_case_used';
    end if;
  end if;

  -- NEW: every non-free case needs Pro while credits are off.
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

revoke all on function public.sim_start_encounter(uuid) from public, anon;
grant execute on function public.sim_start_encounter(uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- 2. submit_score: no writing under somebody else's account id
--
-- Before: anyone (even without signing in) could submit a score for ANY
-- player_id with ANY username, e.g. rename a real user on the leaderboard.
-- After: a signed-in caller may only write their own id; a signed-out device
-- may only write an id that is NOT a real account (its local device id) —
-- exactly what both apps send today.
-- -----------------------------------------------------------------------------
create or replace function public.submit_score(p_player uuid, p_username text, p_xp integer)
returns void
language plpgsql
security definer
set search_path = public
as $function$
begin
  if p_player is null then return; end if;
  if auth.uid() is not null then
    if p_player <> auth.uid() then return; end if;
  elsif exists (select 1 from auth.users u where u.id = p_player) then
    return;   -- signed out: may not write under a real account's id
  end if;

  insert into public.leaderboard (player_id, username, xp, updated_at)
  values (
    p_player,
    left(coalesce(nullif(trim(p_username), ''), 'Anonymous'), 40),
    least(greatest(coalesce(p_xp, 0), 0), 100000000),
    now()
  )
  on conflict (player_id) do update
    set username   = left(coalesce(nullif(trim(excluded.username), ''), 'Anonymous'), 40),
        xp         = greatest(public.leaderboard.xp, excluded.xp),
        updated_at = now();
end $function$;

-- -----------------------------------------------------------------------------
-- 3. Remove public EXECUTE from internal / unused functions
--
--  increment_ai_usage(uid) — anyone could inflate ANY user's AI usage counter.
--                            Not called by any app or edge function.
--  is_pro(uid)             — anyone could look up whether any user id is Pro.
--                            Only used inside other server functions (they run
--                            as the owner, so they keep working).
--  _sim_owned_case         — internal helper.
--  sim_perform_exam, sim_order_investigation, sim_submit_diagnosis,
--  sim_submit_treatment, grade_simulator_encounter
--                          — the old step-by-step simulator. No app calls them
--                            any more; they let a player read a case's answers
--                            and overwrite their own score.
--  _credits_carry, _credits_json, gen_referral_code, strip_answers, strip_case
--                          — internal helpers.
-- (sim_set_phase stays: the Flutter app still calls it.)
-- -----------------------------------------------------------------------------
revoke execute on function public.increment_ai_usage(uuid)                  from public, anon, authenticated;
grant  execute on function public.increment_ai_usage(uuid)                  to service_role;  -- edge-function daily caps
revoke execute on function public.is_pro(uuid)                              from public, anon, authenticated;
revoke execute on function public._sim_owned_case(uuid)                     from public, anon, authenticated;
revoke execute on function public.sim_perform_exam(uuid, text)              from public, anon, authenticated;
revoke execute on function public.sim_order_investigation(uuid, text)       from public, anon, authenticated;
revoke execute on function public.sim_submit_diagnosis(uuid, text)          from public, anon, authenticated;
revoke execute on function public.sim_submit_treatment(uuid, text)          from public, anon, authenticated;
revoke execute on function public.grade_simulator_encounter(uuid)           from public, anon, authenticated;
revoke execute on function public._credits_carry(public.credit_accounts)    from public, anon, authenticated;
revoke execute on function public._credits_json(public.credit_accounts, boolean) from public, anon, authenticated;
revoke execute on function public.gen_referral_code()                       from public, anon, authenticated;
revoke execute on function public.strip_answers(jsonb)                      from public, anon, authenticated;
revoke execute on function public.strip_case(jsonb)                         from public, anon, authenticated;

-- Functions that already refuse signed-out callers: take them off the anon API too.
revoke execute on function public.sim_set_phase(uuid, text)                 from public, anon;
revoke execute on function public.get_simulator_cases()                     from public, anon;
revoke execute on function public.get_league(integer)                       from public, anon;
revoke execute on function public.report_league(integer, text, integer, integer, integer, text) from public, anon;
revoke execute on function public.redeem_referral(text)                     from public, anon;
revoke execute on function public.referral_stats()                          from public, anon;
grant  execute on function public.sim_set_phase(uuid, text), public.get_simulator_cases(),
                           public.get_league(integer),
                           public.report_league(integer, text, integer, integer, integer, text),
                           public.redeem_referral(text), public.referral_stats()
                        to authenticated;

-- -----------------------------------------------------------------------------
-- 4. devices: drop the "anyone may insert anything" policy
-- Both apps register through the register_device() RPC (security definer),
-- which does not need this policy. Direct inserts into the table now fail.
-- -----------------------------------------------------------------------------
drop policy if exists "register device" on public.devices;

-- -----------------------------------------------------------------------------
-- 5. Pin search_path on the functions the linter flagged
-- -----------------------------------------------------------------------------
alter function public.gen_referral_code()                        set search_path = public;
alter function public.strip_case(jsonb)                          set search_path = public;
alter function public.strip_answers(jsonb)                       set search_path = public;
alter function public._credits_json(public.credit_accounts, boolean) set search_path = public;
alter function public._credits_carry(public.credit_accounts)     set search_path = public;

-- -----------------------------------------------------------------------------
-- 6. case-images bucket: cap size + file types (uploads were unlimited)
-- Only admins can upload. The Admin app uploads JPEG/PNG images and guideline PDFs.
-- -----------------------------------------------------------------------------
update storage.buckets
   set file_size_limit    = 20971520,   -- 20 MB
       allowed_mime_types = array['image/jpeg','image/png','image/webp','image/heic','image/gif','application/pdf']
 where id = 'case-images';

commit;
