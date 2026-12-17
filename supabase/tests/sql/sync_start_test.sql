-- Migration 7 tests: profile CAS + no-regression backstop, idempotent encounter start.
-- Runs on the throwaway local cluster only (run.sh). Concurrency is tested in run.sh
-- with parallel psql sessions.
\set ON_ERROR_STOP 1
\set QUIET 1
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin if c is not true then raise exception 'FAIL: %', m; end if; raise notice 'pass: %', m; end $$;
\set A '00000000-0000-0000-0000-00000000000a'
\set B '00000000-0000-0000-0000-00000000000b'
\set C '00000000-0000-0000-0000-00000000000c'
insert into auth.users(id) values (:'C') on conflict do nothing;
insert into public.simulator_cases(id, slug, title, is_published, is_free, intro) values
  ('22222222-2222-2222-2222-222222222222', 'free1', 'Free case', true, true, '{"t":"free"}'),
  ('33333333-3333-3333-3333-333333333333', 'paid1', 'Paid case', true, false, '{"t":"paid"}')
  on conflict do nothing;
-- Pin preconditions (earlier test files change them): credits OFF, A not Pro, B Pro.
insert into public.app_flags(key, enabled) values ('credits_enabled', false) on conflict (key) do update set enabled = false;
update public.subscribers set is_active = false, expires_at = null where user_id = :'A';
update public.subscribers set is_active = true, expires_at = null where user_id = :'B';

-- ===== A. profiles ==========================================================
select pg_temp.ok((select bool_and(version = 0) from public.profiles), 'existing profiles start at version 0');

begin; select set_config('request.jwt.claim.sub', :'A', true); set local role authenticated;
select public.save_profile('{"lifetimeXP":100,"coins":500,"solvedCaseIDs":["a"],"activeDays":[1,2],"sim":{"solvedSimCaseIDs":["x"],"freeSimCaseUsed":true,"lastSimWeek":3},"gold":2}', 0) as r \gset
commit;
select pg_temp.ok((:'r'::jsonb->>'ok')::boolean and (:'r'::jsonb->>'version')::int = 1 and not (:'r'::jsonb ? 'adjusted'), 'CAS save with the right version succeeds (v1)');

begin; select set_config('request.jwt.claim.sub', :'A', true); set local role authenticated;
select public.save_profile('{"lifetimeXP":999}', 0) as r \gset
commit;
select pg_temp.ok(:'r'::jsonb->>'conflict' = 'true' and (:'r'::jsonb->>'version')::int = 1
                  and (:'r'::jsonb->'state'->>'lifetimeXP')::int = 100, 'stale version → conflict with current state, nothing written');

-- A regressed state through the CAS path: counters/sets restored, coins may go down.
begin; select set_config('request.jwt.claim.sub', :'A', true); set local role authenticated;
select public.save_profile('{"lifetimeXP":40,"coins":300,"solvedCaseIDs":["b"],"activeDays":[2,3],"sim":{"solvedSimCaseIDs":[],"freeSimCaseUsed":false,"lastSimWeek":4},"gold":1}', 1) as r \gset
commit;
select pg_temp.ok((:'r'::jsonb->>'adjusted')::boolean and (:'r'::jsonb->>'version')::int = 2, 'regressed save is accepted but marked adjusted (v2)');
select pg_temp.ok((state->>'lifetimeXP')::int = 100 and (state->>'gold')::int = 2, 'lifetimeXP / gold never go down')
  from public.profiles where user_id = :'A';
select pg_temp.ok(state->'solvedCaseIDs' = '["b","a"]'::jsonb and state->'activeDays' = '[2,3,1]'::jsonb, 'solved IDs / active days are unioned')
  from public.profiles where user_id = :'A';
select pg_temp.ok(state->'sim'->'solvedSimCaseIDs' = '["x"]'::jsonb and state->'sim'->'freeSimCaseUsed' = 'true'::jsonb
                  and (state->'sim'->>'lastSimWeek')::int = 4, 'sim: solved IDs kept, free case stays used, other sim fields as sent')
  from public.profiles where user_id = :'A';
select pg_temp.ok((state->>'coins')::int = 300, 'non-monotonic fields (coins) take the new value')
  from public.profiles where user_id = :'A';

-- An OLD build's plain upsert (no RPC) bumps the version and is backstopped too.
begin; select set_config('request.jwt.claim.sub', :'A', true); set local role authenticated;
insert into public.profiles(user_id, state, updated_at) values (:'A', '{"lifetimeXP":0,"coins":500}', now() - interval '1 day')
  on conflict (user_id) do update set state = excluded.state, updated_at = excluded.updated_at;
commit;
select pg_temp.ok(version = 3 and (state->>'lifetimeXP')::int = 100 and state->'solvedCaseIDs' = '["b","a"]'::jsonb
                  and updated_at > now() - interval '1 minute', 'legacy upsert: version bumped, progress protected, updated_at = server time')
  from public.profiles where user_id = :'A';

-- Missing row: create with expected 0/null; expected > 0 → conflict.
begin; select set_config('request.jwt.claim.sub', :'C', true); set local role authenticated;
select public.save_profile('{"lifetimeXP":5}', 7) as r \gset
commit;
select pg_temp.ok(:'r'::jsonb->>'conflict' = 'true' and not exists (select 1 from public.profiles where user_id = :'C'), 'no row + expected 7 → conflict, nothing created');
begin; select set_config('request.jwt.claim.sub', :'C', true); set local role authenticated;
select public.save_profile('{"lifetimeXP":5}', null) as r \gset
commit;
select pg_temp.ok((:'r'::jsonb->>'ok')::boolean and (:'r'::jsonb->>'version')::int = 1, 'no row + expected null → created at v1');

-- Isolation and permissions.
begin; select set_config('request.jwt.claim.sub', :'A', true); set local role authenticated;
select public.save_profile('{"hacked":true}', 1) as r \gset
commit;
select pg_temp.ok((select state ? 'hacked' from public.profiles where user_id = :'B') is false
                  and (select state ? 'hacked' from public.profiles where user_id = :'C') is false, 'save_profile only ever writes the caller''s own row');
do $$ begin
  set local role anon;
  begin perform public.save_profile('{}', 0); raise exception 'FAIL: anon executed save_profile';
  exception when insufficient_privilege then raise notice 'pass: anon cannot call save_profile'; end;
end $$;
do $$ begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', true);
  set local role authenticated;
  begin perform public.save_profile('[1,2]', 0); raise exception 'FAIL: array accepted';
  exception when raise_exception then if sqlerrm <> 'invalid_state' then raise; end if; raise notice 'pass: non-object state rejected (invalid_state)'; end;
  begin perform public._profile_no_regress('{}', '{}'); raise exception 'FAIL: helper callable';
  exception when insufficient_privilege then raise notice 'pass: internal helpers not callable by app users'; end;
end $$;

-- ===== B. encounter start ===================================================
\set F '22222222-2222-2222-2222-222222222222'
\set P '33333333-3333-3333-3333-333333333333'
\set R1 'f0000000-0000-0000-0000-000000000001'
\set R2 'f0000000-0000-0000-0000-000000000002'
begin; select set_config('request.jwt.claim.sub', :'A', true); set local role authenticated;
select public.sim_start_encounter(:'F', :'R1') as s1 \gset
select public.sim_start_encounter(:'F', :'R1') as s2 \gset
select public.sim_start_encounter(:'F', :'R2') as s3 \gset
select public.sim_start_encounter(p_case => :'F') as s4 \gset
commit;
select pg_temp.ok(not (:'s1'::jsonb ? 'reused') and :'s1'::jsonb->'intro' = '{"t":"free"}', 'first start creates an encounter (same response shape)');
select pg_temp.ok(:'s2'::jsonb->>'encounter_id' = :'s1'::jsonb->>'encounter_id' and (:'s2'::jsonb->>'reused')::boolean, 'same request id → same encounter');
select pg_temp.ok(:'s3'::jsonb->>'encounter_id' = :'s1'::jsonb->>'encounter_id', 'double tap with a new request id inside 15 s → same untouched encounter');
select pg_temp.ok(:'s4'::jsonb->>'encounter_id' = :'s1'::jsonb->>'encounter_id', 'old-app call {p_case} still works and is deduplicated');
select pg_temp.ok((select count(*) from public.simulator_encounters where user_id = :'A' and case_id = :'F') = 1, 'free case: exactly one encounter for A');

-- Once the case has been played, the free case can't be opened again.
insert into public.simulator_encounter_events(encounter_id, event_type) values ((:'s1'::jsonb->>'encounter_id')::uuid, 'SPEAK');
do $$ begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', true);
  set local role authenticated;
  begin perform public.sim_start_encounter('22222222-2222-2222-2222-222222222222', 'f0000000-0000-0000-0000-000000000003');
        raise exception 'FAIL: free case opened twice';
  exception when raise_exception then if sqlerrm <> 'free_case_used' then raise; end if; raise notice 'pass: played free case → free_case_used (unchanged rule)'; end;
end $$;
begin; select set_config('request.jwt.claim.sub', :'A', true); set local role authenticated;
select public.sim_start_encounter(:'F', :'R1') as s5 \gset
commit;
select pg_temp.ok(:'s5'::jsonb->>'encounter_id' = :'s1'::jsonb->>'encounter_id', 'a delayed retry of the original request still gets its encounter (not an error)');

-- Pro user: a touched encounter or one older than 15 s is NOT reused (a genuine restart).
begin; select set_config('request.jwt.claim.sub', :'B', true); set local role authenticated;
select public.sim_start_encounter(:'P', 'e0000000-0000-0000-0000-000000000001') as p1 \gset
commit;
insert into public.simulator_encounter_events(encounter_id, event_type) values ((:'p1'::jsonb->>'encounter_id')::uuid, 'SPEAK');
begin; select set_config('request.jwt.claim.sub', :'B', true); set local role authenticated;
select public.sim_start_encounter(:'P', 'e0000000-0000-0000-0000-000000000002') as p2 \gset
commit;
select pg_temp.ok(:'p2'::jsonb->>'encounter_id' <> :'p1'::jsonb->>'encounter_id', 'touched encounter → a new start creates a new one');
update public.simulator_encounters set started_at = now() - interval '20 seconds' where id = (:'p2'::jsonb->>'encounter_id')::uuid;
begin; select set_config('request.jwt.claim.sub', :'B', true); set local role authenticated;
select public.sim_start_encounter(:'P', 'e0000000-0000-0000-0000-000000000003') as p3 \gset
commit;
select pg_temp.ok(:'p3'::jsonb->>'encounter_id' <> :'p2'::jsonb->>'encounter_id', 'untouched but older than 15 s → new encounter');

-- Request ids are per user: B reusing A's request id gets B's own new encounter.
begin; select set_config('request.jwt.claim.sub', :'B', true); set local role authenticated;
select public.sim_start_encounter(:'F', :'R1') as b1 \gset
commit;
select pg_temp.ok(:'b1'::jsonb->>'encounter_id' <> :'s1'::jsonb->>'encounter_id'
                  and (select user_id from public.simulator_encounters where id = (:'b1'::jsonb->>'encounter_id')::uuid) = :'B', 'request ids are scoped per user');

-- Non-Pro, paid case, credits off → pro_required (unchanged).
do $$ begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', true);
  set local role authenticated;
  begin perform public.sim_start_encounter('33333333-3333-3333-3333-333333333333');
        raise exception 'FAIL: non-pro started paid case';
  exception when raise_exception then if sqlerrm <> 'pro_required' then raise; end if; raise notice 'pass: non-Pro paid case → pro_required (unchanged)'; end;
  reset role;
  set local role anon;
  begin perform public.sim_start_encounter('22222222-2222-2222-2222-222222222222');
        raise exception 'FAIL: anon started';
  exception when insufficient_privilege then raise notice 'pass: anon cannot call sim_start_encounter'; end;
end $$;
select pg_temp.ok(not exists (select 1 from pg_proc where proname = 'sim_start_encounter' and pronargs = 1), 'single sim_start_encounter overload (no ambiguity)');
\echo SYNC_START_SEQUENTIAL_DONE
