\set ON_ERROR_STOP 1
\set A '''00000000-0000-0000-0000-00000000000a'''
\set B '''00000000-0000-0000-0000-00000000000b'''
\set EA '''aaaaaaaa-0000-0000-0000-00000000000a'''

create or replace function pg_temp.ok(c boolean, msg text) returns void language plpgsql as $$
begin if c is distinct from true then raise exception 'FAIL: %', msg; end if; raise notice 'pass: %', msg; end $$;

-- ---------- 1. rate limits / kill switch / overdraft ----------
begin;
update ai_limit_config set value = 3 where key = 'sim_requests_per_minute';
select pg_temp.ok((sim_request_guard(:A, :EA, true, false)->>'allowed')::boolean, 'req 1 allowed');
select pg_temp.ok((sim_request_guard(:A, :EA, true, false)->>'allowed')::boolean, 'req 2 allowed');
select pg_temp.ok((sim_request_guard(:A, :EA, true, false)->>'allowed')::boolean, 'req 3 allowed');
select pg_temp.ok(sim_request_guard(:A, :EA, true, false)->>'error' = 'rate_limited', 'req 4 rate limited (per-minute)');
select pg_temp.ok((sim_request_guard(:B, null, true, false)->>'allowed')::boolean, 'other user unaffected');
select pg_temp.ok((sim_request_guard(:A, :EA, false, false)->>'allowed')::boolean, 'non-AI request (p_count=false) not limited');
rollback;
begin;
update ai_limit_config set value = 2 where key = 'sim_requests_per_day';
select sim_request_guard(:A, :EA, true, false); select sim_request_guard(:A, :EA, true, false);
select pg_temp.ok((sim_request_guard(:A, :EA, true, false)->>'scope') = 'day', 'per-day limit');
update ai_limit_config set value = 1 where key = 'global_ai_requests_per_day';
select pg_temp.ok((sim_request_guard(:B, null, true, false)->>'scope') = 'global', 'global safeguard');
update ai_limit_config set value = 1 where key = 'ai_kill_switch';
select pg_temp.ok((sim_request_guard(:B, null, true, false)->>'error') = 'feature_disabled', 'kill switch');
rollback;
begin;
-- overdraft: B at 0 credits with 99 unpaid in this encounter → allowed; 100 → refused
update credit_accounts set paid_credits = 0, free_credits = 0 where user_id = :B;
insert into credit_ledger(user_id, kind, ref, meta) values (:B, 'charge', 'bbbbbbbb-0000-0000-0000-00000000000b', '{"unpaid": 60}'),
  (:B, 'charge', 'bbbbbbbb-0000-0000-0000-00000000000b:r1', '{"unpaid": 39}');
select pg_temp.ok((sim_request_guard(:B, 'bbbbbbbb-0000-0000-0000-00000000000b', false, true)->>'allowed')::boolean, 'overdraft 99 < 100 allowed');
insert into credit_ledger(user_id, kind, ref, meta) values (:B, 'charge', 'bbbbbbbb-0000-0000-0000-00000000000b:r2', '{"unpaid": 1}');
select pg_temp.ok(sim_request_guard(:B, 'bbbbbbbb-0000-0000-0000-00000000000b', false, true)->>'error' = 'insufficient_credits', 'overdraft cap reached');
select pg_temp.ok((sim_request_guard(:A, :EA, false, true)->>'allowed')::boolean, 'positive balance never blocked by overdraft');
rollback;

-- ---------- 2. idempotent charge ----------
begin;
select pg_temp.ok((credits_charge_once(:A, 0.05, 'sim_turn', 'aaaaaaaa-0000-0000-0000-00000000000a:req-0001', '{}')->>'total')::numeric = 45, 'first charge deducts 5 credits');
select pg_temp.ok((credits_charge_once(:A, 0.05, 'sim_turn', 'aaaaaaaa-0000-0000-0000-00000000000a:req-0001', '{}')->>'duplicate')::boolean, 'duplicate charge refused');
select pg_temp.ok((select paid_credits from credit_accounts where user_id = :A) = 45, 'balance charged once');
select pg_temp.ok((select count(*) from credit_ledger where ref = 'aaaaaaaa-0000-0000-0000-00000000000a:req-0001') = 1, 'one ledger row');
select pg_temp.ok((credits_charge_once(:A, 0.02, 'sim_turn', 'aaaaaaaa-0000-0000-0000-00000000000a:req-0002', '{}')->>'total')::numeric = 43, 'different request charged');
do $$ begin perform credits_charge_once('00000000-0000-0000-0000-00000000000a', 0.01, 'x', 'no-colon', '{}'); raise exception 'FAIL: bare ref accepted';
exception when raise_exception then if sqlerrm like 'FAIL%' then raise; end if; raise notice 'pass: bare ref rejected'; end $$;
do $$ begin insert into credit_ledger(user_id, kind, ref) values ('00000000-0000-0000-0000-00000000000a','charge','aaaaaaaa-0000-0000-0000-00000000000a:req-0002');
  raise exception 'FAIL: unique index missing'; exception when unique_violation then raise notice 'pass: unique index backstop'; end $$;
-- legacy refs (bare encounter id) still allow many charges
insert into credit_ledger(user_id, kind, ref) values (:A,'charge',:EA), (:A,'charge',:EA);
select pg_temp.ok(true, 'legacy bare refs unaffected');
-- zero-balance charge records unpaid (credit model unchanged)
update credit_accounts set paid_credits = 1 where user_id = :A;
select credits_charge_once(:A, 0.03, 'sim_turn', 'aaaaaaaa-0000-0000-0000-00000000000a:req-0003', '{}');
select pg_temp.ok((select (meta->>'unpaid')::numeric from credit_ledger where ref = 'aaaaaaaa-0000-0000-0000-00000000000a:req-0003') = 2, 'unpaid recorded like credits_charge');
rollback;

-- ---------- 3. request de-duplication ----------
begin;
select pg_temp.ok(sim_request_claim(:EA, 'req-abcdef01', :A)->>'state' = 'new', 'claim new');
select pg_temp.ok(sim_request_claim(:EA, 'req-abcdef01', :A)->>'state' = 'processing', 'same id while running → processing');
select pg_temp.ok(sim_request_claim(:EA, 'req-abcdef01', :B)->>'state' = 'forbidden', 'other user cannot claim');
select sim_request_finish(:EA, 'req-abcdef01', true, '{"reply":"hi"}');
select pg_temp.ok(sim_request_claim(:EA, 'req-abcdef01', :A)->'response'->>'reply' = 'hi', 'replay stored response');
select sim_request_claim(:EA, 'req-abcdef02', :A); select sim_request_finish(:EA, 'req-abcdef02', false);
select pg_temp.ok(sim_request_claim(:EA, 'req-abcdef02', :A)->>'state' = 'new', 'failed request may retry');
select sim_request_claim(:EA, 'req-abcdef03', :A);
update sim_requests set updated_at = now() - interval '5 minutes' where request_id = 'req-abcdef03';
select pg_temp.ok((sim_request_claim(:EA, 'req-abcdef03', :A)->>'reclaimed')::boolean, 'stale processing reclaimed');
rollback;

-- ---------- 4. optimistic state version ----------
begin;
select pg_temp.ok(sim_save_state(:EA, '{"t":1}', 0) = 1, 'save v0→1');
select pg_temp.ok(sim_save_state(:EA, '{"t":"stale"}', 0) is null, 'stale write rejected');
select pg_temp.ok((select state->>'t' from simulator_patient_state where encounter_id = :EA) = '1', 'stale write did not land');
select pg_temp.ok(sim_save_state(:EA, '{"t":2}', 1) = 2, 'save v1→2');
rollback;

-- ---------- 5. debrief claim ----------
begin;
select pg_temp.ok((sim_debrief_claim(:EA, 'end')->>'claimed')::boolean, 'end claims debrief');
select pg_temp.ok(sim_debrief_claim(:EA, 'end')->>'status' = 'processing', 'second end sees processing');
select pg_temp.ok(sim_debrief_claim(:EA, 'complete')->>'status' = 'processing', 'complete while processing waits');
select sim_debrief_finish(:EA, 'partial', '{"pending":["clinical_reasoning"]}');
select pg_temp.ok(sim_debrief_claim(:EA, 'end')->'report'->'pending'->>0 = 'clinical_reasoning', 'end returns stored partial (no rerun)');
select pg_temp.ok((sim_debrief_claim(:EA, 'complete')->>'claimed')::boolean, 'complete claims partial');
select sim_debrief_finish(:EA, 'complete', '{"pending":[]}');
select pg_temp.ok(sim_debrief_claim(:EA, 'complete')->>'status' = 'complete', 'complete returns stored');
select pg_temp.ok(not (sim_debrief_claim(:EA, 'end')->>'claimed')::boolean, 'no rerun after complete');
update simulator_encounters set debrief_status = 'processing', debrief_started_at = now() - interval '10 minutes' where id = :EA;
select pg_temp.ok((sim_debrief_claim(:EA, 'end')->>'claimed')::boolean, 'stale processing reclaimed');
select sim_debrief_finish(:EA, 'failed', null, 'boom');
select pg_temp.ok((sim_debrief_claim(:EA, 'end')->>'claimed')::boolean, 'failed debrief can retry');
rollback;
do $$ begin insert into simulator_performance(encounter_id) values ('aaaaaaaa-0000-0000-0000-00000000000a');
  raise exception 'FAIL: duplicate performance allowed'; exception when unique_violation then raise notice 'pass: one performance row per encounter'; end $$;

-- ---------- 6. RevenueCat ----------
begin;
select pg_temp.ok((rc_event_begin('ev1', :A, 'RENEWAL', 'pro_monthly', now())->>'proceed')::boolean, 'new event proceeds');
select pg_temp.ok((rc_event_begin('ev1', :A, 'RENEWAL', 'pro_monthly', now())->>'in_progress')::boolean, 'concurrent duplicate → in_progress');
select rc_event_finish('ev1', 'failed', null, 'credit rpc failed');
select pg_temp.ok((rc_event_begin('ev1', :A, 'RENEWAL', 'pro_monthly', now())->>'retry')::boolean, 'failed event retried by RC');
select rc_event_finish('ev1', 'done', '{}');
select pg_temp.ok((rc_event_begin('ev1', :A, 'RENEWAL', 'pro_monthly', now())->>'duplicate')::boolean, 'processed event acknowledged as duplicate');
-- ordering: renewal (t=now) then a delayed EXPIRATION from earlier (t=now-2d)
select rc_apply_subscriber(:A, true, now() + interval '30 days', now(), 'RENEWAL');
select pg_temp.ok(rc_apply_subscriber(:A, false, now() - interval '1 day', now() - interval '2 days', 'EXPIRATION')->>'reason' = 'stale_event', 'older event ignored');
select pg_temp.ok(is_pro(:A), 'still Pro after delayed expiration');
-- EXPIRATION with a newer timestamp but for an earlier period's expiry
select pg_temp.ok(rc_apply_subscriber(:A, false, now() - interval '1 hour', now() + interval '1 second', 'EXPIRATION')->>'reason' = 'superseded_by_renewal', 'expiration of old period ignored');
select pg_temp.ok(is_pro(:A), 'renewed user not downgraded');
-- refund (CANCELLATION with past expiry) still revokes
select pg_temp.ok((rc_apply_subscriber(:A, false, now() - interval '1 minute', now() + interval '2 seconds', 'CANCELLATION')->>'applied')::boolean, 'refund cancellation applied');
select pg_temp.ok(not is_pro(:A), 'refund revokes Pro');
-- legit expiration of the current period applies
select rc_apply_subscriber(:B, true, now() + interval '1 second', now() - interval '30 days', 'INITIAL_PURCHASE');
select pg_temp.ok((rc_apply_subscriber(:B, false, now(), now(), 'EXPIRATION')->>'applied')::boolean, 'real expiration applied');
-- first event for a user with no last_event_at is applied like today
select pg_temp.ok((rc_apply_subscriber('00000000-0000-0000-0000-0000000000ad', true, null, null, 'NON_RENEWING_PURCHASE')->>'applied')::boolean, 'no timestamp → applied');
rollback;
do $$ begin insert into referral_rewards(user_id, status) values ('00000000-0000-0000-0000-00000000000a','pending'), ('00000000-0000-0000-0000-00000000000a','pending');
  raise exception 'FAIL'; exception when unique_violation then raise notice 'pass: referral reward claim is unique'; end $$;

-- ---------- 7. content delta ----------
begin;
alter table content disable trigger content_touch_updated_at;
insert into content(id, kind, payload, created_at, updated_at) values
  ('c0000000-0000-0000-0000-000000000001', 'clinical', '{"diagnoses":[{"name":"x","correct":true}]}', now() - interval '2 days', now() - interval '2 days'),
  ('c0000000-0000-0000-0000-000000000002', 'daily', '{}', now() - interval '2 days', now() - interval '2 days'),
  ('c0000000-0000-0000-0000-000000000003', 'mcq', '{}', now() - interval '2 days', now() - interval '2 days');
alter table content enable trigger content_touch_updated_at;
select pg_temp.ok(jsonb_array_length(get_cases_delta(null)->'changed') = (select count(*) from get_cases()), 'full delta = get_cases rows');
select pg_temp.ok(get_cases_delta(null)->'changed' @> '[{"id":"c0000000-0000-0000-0000-000000000001"}]' and not (get_cases_delta(null)->'changed'->0->'payload'->'diagnoses'->0 ? 'correct'), 'answers stripped');
select pg_temp.ok(not (get_cases_delta(null)->'ids' @> '["c0000000-0000-0000-0000-000000000003"]'), 'mcq excluded');
update content set payload = '{"v":2}' where id = 'c0000000-0000-0000-0000-000000000002';
select pg_temp.ok((select updated_at > now() - interval '1 minute' from content where id = 'c0000000-0000-0000-0000-000000000002'), 'update bumps updated_at');
select pg_temp.ok(get_cases_delta(now() - interval '1 hour')->'changed' @> '[{"id":"c0000000-0000-0000-0000-000000000002"}]'
              and not (get_cases_delta(now() - interval '1 hour')->'changed' @> '[{"id":"c0000000-0000-0000-0000-000000000001"}]'), 'delta returns only changed rows');
rollback;

-- ---------- 8. register_push_device equivalence ----------
create temp table tz_cases(tz text);
insert into tz_cases select name from pg_timezone_names;
insert into tz_cases values ('GMT+5'), ('EST'), ('Not/AZone'), (''), (null), ('UTC'), ('Etc/GMT+5'), ('europe/london'), (repeat('A', 100));
do $$ declare r record; v_new text; v_old text; n int := 0; begin
  for r in select tz from tz_cases loop
    delete from devices where apns_token = 'tok-eq';
    perform register_push_device('tok-eq', r.tz, 'ios');
    select timezone into v_new from devices where apns_token = 'tok-eq';
    v_old := (select name from pg_timezone_names where name = r.tz);
    if v_new is distinct from v_old then raise exception 'FAIL: tz % new=% old=%', r.tz, v_new, v_old; end if;
    n := n + 1;
  end loop;
  raise notice 'pass: register_push_device timezone identical to old behaviour for % inputs', n;
end $$;
select register_push_device('', 'UTC', 'ios');
select pg_temp.ok(not exists (select 1 from devices where apns_token = ''), 'empty token ignored');
select register_push_device('tok-a', 'Asia/Tokyo', 'android');
select pg_temp.ok((select platform from devices where apns_token = 'tok-a') = 'android', 'platform stored');

-- ---------- 9. privileges: new service functions are NOT callable by app users ----------
do $$ declare f text; begin
  foreach f in array array['sim_request_guard(uuid,uuid,boolean,boolean)','credits_charge_once(uuid,numeric,text,text,jsonb)',
    'sim_request_claim(uuid,text,uuid,integer)','sim_request_finish(uuid,text,boolean,jsonb)','sim_save_state(uuid,jsonb,bigint)',
    'sim_debrief_claim(uuid,text,integer)','sim_debrief_finish(uuid,text,jsonb,text)','rc_event_begin(text,text,text,text,timestamp with time zone)',
    'rc_event_finish(text,text,jsonb,text)','rc_apply_subscriber(uuid,boolean,timestamp with time zone,timestamp with time zone,text)','_ai_limit(text,numeric)'] loop
    if has_function_privilege('anon', 'public.' || f, 'execute') or has_function_privilege('authenticated', 'public.' || f, 'execute') then
      raise exception 'FAIL: % executable by app users', f; end if;
    if not has_function_privilege('service_role', 'public.' || f, 'execute') then raise exception 'FAIL: % not executable by service_role', f; end if;
  end loop;
  if not has_function_privilege('anon', 'public.get_cases_delta(timestamp with time zone)', 'execute') then raise exception 'FAIL: get_cases_delta not public like get_cases'; end if;
  if has_table_privilege('authenticated', 'public.sim_requests', 'select') or has_table_privilege('anon', 'public.ai_limit_config', 'select')
     or has_table_privilege('authenticated', 'public.rc_webhook_events', 'select') then raise exception 'FAIL: new tables readable by app users'; end if;
  raise notice 'pass: privileges';
end $$;
select 'ALL MIGRATION TESTS PASSED' as result;
