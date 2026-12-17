-- RLS isolation test: user A must see ONLY A's rows; anon sees none; writes to
-- another user's profile are refused. Run before AND after the RLS migration.
\set ON_ERROR_STOP 1
create or replace function pg_temp.check_rls() returns text language plpgsql as $$
declare t text; n_own int; n_all int; tables text[] := array['credit_accounts','credit_ledger','profiles',
  'simulator_encounters','simulator_encounter_events','simulator_patient_state','simulator_model_calls',
  'simulator_performance','subscribers'];
begin
  -- as user A
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', true);
  execute 'set local role authenticated';
  foreach t in array tables loop
    execute format('select count(*) from public.%I', t) into n_all;
    if n_all <> 1 then raise exception 'RLS FAIL: user A sees % rows in % (expected exactly own 1)', n_all, t; end if;
  end loop;
  select count(*) into n_all from public.admins; if n_all <> 0 then raise exception 'RLS FAIL: non-admin sees admins'; end if;
  begin
    insert into public.profiles(user_id, state) values ('00000000-0000-0000-0000-0000000000ad', '{}');
    raise exception 'RLS FAIL: A inserted a profile for another user';
  exception when insufficient_privilege then null; end;
  update public.profiles set state = '{"hacked":true}' where user_id = '00000000-0000-0000-0000-00000000000b';
  get diagnostics n_all = row_count; if n_all <> 0 then raise exception 'RLS FAIL: A updated B''s profile'; end if;
  begin
    insert into public.content(kind, payload) values ('clinical', '{}');
    raise exception 'RLS FAIL: non-admin wrote content';
  exception when insufficient_privilege then null; end;
  execute 'reset role';
  -- as admin: can write content, sees only own admin row
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ad', true);
  execute 'set local role authenticated';
  insert into public.content(kind, payload) values ('daily', '{"t":"rls"}');
  select count(*) into n_own from public.admins; if n_own <> 1 then raise exception 'RLS FAIL: admin self read'; end if;
  select count(*) into n_own from public.credit_ledger; if n_own <> 0 then raise exception 'RLS FAIL: admin sees others ledger'; end if;
  execute 'reset role';
  -- anon
  perform set_config('request.jwt.claim.sub', '', true);
  execute 'set local role anon';
  foreach t in array tables loop
    execute format('select count(*) from public.%I', t) into n_all;
    if n_all <> 0 then raise exception 'RLS FAIL: anon sees % rows in %', n_all, t; end if;
  end loop;
  execute 'reset role';
  return 'RLS OK';
end $$;
begin; select pg_temp.check_rls(); rollback;
