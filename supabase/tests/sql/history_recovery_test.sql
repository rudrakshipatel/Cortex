-- Migration 8 tests: profile history, sync-metadata preservation, recovery copies.
-- Runs on the throwaway local cluster only (run.sh), after sync_start_test.sql.
\set ON_ERROR_STOP 1
\set QUIET 1
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin if c is not true then raise exception 'FAIL: %', m; end if; raise notice 'pass: %', m; end $$;
\set E '00000000-0000-0000-0000-00000000000e'
\set F '00000000-0000-0000-0000-00000000000f'
insert into auth.users(id) values (:'E'), (:'F') on conflict do nothing;

-- ===== A. history =============================================================
begin; select set_config('request.jwt.claim.sub', :'E', true); set local role authenticated;
select public.save_profile('{"lifetimeXP":10,"_sync":{"saves":{"d1":{"id":"s1","n":1}}}}', 0) as r \gset
commit;
select pg_temp.ok((select count(*) from public.profile_history where user_id = :'E') = 0, 'first insert keeps no history (nothing earlier)');
do $$ declare i int; begin
  for i in 1..14 loop
    perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000e', true);
    execute 'set local role authenticated';
    perform public.save_profile(jsonb_build_object('lifetimeXP', 10 + i * 5, '_sync', jsonb_build_object('saves', jsonb_build_object('d1', jsonb_build_object('id', 's'||(i+1), 'n', i+1)))), i::bigint);
    execute 'reset role';
  end loop; end $$;
select pg_temp.ok((select version from public.profiles where user_id = :'E') = 15, '15 saves → version 15');
select pg_temp.ok((select count(*) from public.profile_history where user_id = :'E') = 10
                  and (select min(version) from public.profile_history where user_id = :'E') = 5
                  and (select max(version) from public.profile_history where user_id = :'E') = 14,
                  'only the last 10 previous versions are kept (v5..v14)');
select pg_temp.ok((select (state->>'lifetimeXP')::int from public.profile_history where user_id = :'E' and version = 14) = 75,
                  'a kept version holds exactly the state it had');

begin; select set_config('request.jwt.claim.sub', :'E', true); set local role authenticated;
select public.profile_merge_candidates() as c \gset
commit;
select pg_temp.ok(jsonb_array_length(:'c'::jsonb) = 10 and (:'c'::jsonb->0->>'version')::int = 14, 'candidates: own history, newest first');
begin; select set_config('request.jwt.claim.sub', :'F', true); set local role authenticated;
select public.profile_merge_candidates() as c \gset
select count(*) as n from public.profile_history \gset
commit;
select pg_temp.ok(:'c'::jsonb = '[]'::jsonb and :n = 0, 'another user sees none of E''s history');
begin; set local role anon;
select has_function_privilege('anon', 'public.profile_merge_candidates(int)', 'execute') as x \gset
commit;
select pg_temp.ok(not :'x'::boolean, 'anon cannot call profile_merge_candidates');
do $$ begin
  begin
    perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000e', true);
    execute 'set local role authenticated';
    insert into public.profile_history(user_id, version, state) values ('00000000-0000-0000-0000-00000000000e', 999, '{}');
    raise exception 'FAIL: client wrote history';
  exception when insufficient_privilege then raise notice 'pass: clients cannot write history';
  end;
end $$;
reset role;

-- ===== B. sync metadata kept when an old build drops it ====================
-- Old build: plain upsert of its own view (no _sync / _awards).
update public.profiles set state = jsonb_set(state, '{_awards}', '{"daily:5":{"d":5,"v":{"coins":100}}}') where user_id = :'E';
begin; select set_config('request.jwt.claim.sub', :'E', true); set local role authenticated;
insert into public.profiles(user_id, state) values (:'E', '{"lifetimeXP":200}')
  on conflict (user_id) do update set state = excluded.state;
commit;
select pg_temp.ok((select state->'_sync'->'saves'->'d1'->>'id' from public.profiles where user_id = :'E') = 's15'
                  and (select state->'_awards' ? 'daily:5' from public.profiles where user_id = :'E')
                  and (select (state->>'lifetimeXP')::int from public.profiles where user_id = :'E') = 200,
                  'old-build upsert: _sync and _awards kept, its own fields applied');
begin; select set_config('request.jwt.claim.sub', :'E', true); set local role authenticated;
select version as v from public.profiles where user_id = :'E' \gset
select public.save_profile('{"lifetimeXP":210,"_sync":{"saves":{"d2":{"id":"t1","n":1}}},"_awards":{}}', :v) as r \gset
commit;
select pg_temp.ok((select state->'_sync'->'saves' ? 'd2' and not (state->'_sync'->'saves' ? 'd1') from public.profiles where user_id = :'E')
                  and (select state->'_awards' = '{}'::jsonb from public.profiles where user_id = :'E'),
                  'a new client that sends _sync/_awards is stored as sent (only a MISSING key is filled in)');

-- ===== C. recovery copies ======================================================
begin; select set_config('request.jwt.claim.sub', :'E', true); set local role authenticated;
insert into public.profile_recovery(reason, client, local_state, server_state, shortfall)
  values ('first_sync_no_base', 'ios 1.2.5', '{"lifetimeXP":130}', '{"lifetimeXP":150}', '{"lifetimeXP":{"local":130,"server":150}}');
select count(*) as n from public.profile_recovery \gset
commit;
select pg_temp.ok(:n = 1, 'a user can store and read their own recovery copy');
select pg_temp.ok((select user_id from public.profile_recovery limit 1) = :'E', 'user_id defaults to the caller');
do $$ begin
  begin
    perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000e', true);
    execute 'set local role authenticated';
    insert into public.profile_recovery(user_id, reason, local_state) values ('00000000-0000-0000-0000-00000000000f', 'x', '{}');
    raise exception 'FAIL: wrote a recovery copy for another user';
  exception when insufficient_privilege then raise notice 'pass: cannot write a recovery copy for another user';
  end;
end $$;
reset role;
begin; select set_config('request.jwt.claim.sub', :'F', true); set local role authenticated;
select count(*) as n from public.profile_recovery \gset
commit;
select pg_temp.ok(:n = 0, 'another user cannot read it');
do $$ declare i int; begin
  for i in 1..19 loop
    insert into public.profile_recovery(user_id, reason, local_state) values ('00000000-0000-0000-0000-00000000000e', 'x', '{}');
  end loop;
  begin
    insert into public.profile_recovery(user_id, reason, local_state) values ('00000000-0000-0000-0000-00000000000e', 'x', '{}');
    raise exception 'FAIL: 21st copy accepted';
  exception when raise_exception then raise notice 'pass: at most 20 recovery copies per user per day';
  end;
end $$;
do $$ begin
  begin
    perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000f', true);
    execute 'set local role authenticated';
    update public.profile_recovery set reason = 'y';
    if found then raise exception 'FAIL: client updated a recovery copy'; end if;
    raise notice 'pass: clients cannot modify recovery copies';
  exception when insufficient_privilege then raise notice 'pass: clients cannot modify recovery copies';
  end;
end $$;
reset role;
select 'HISTORY_RECOVERY_DONE';
