-- Make Your Own Cases (20261220000200). Throwaway local cluster only.
\set ON_ERROR_STOP 1
\set QUIET 1
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$
begin if c is not true then raise exception 'FAIL: %', m; end if; raise notice 'pass: %', m; end $$;
-- Runs p_sql as a signed-in player; returns 'ok' or the error text.
create or replace function pg_temp.try_as(p_uid text, p_sql text) returns text language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', p_uid, true); execute 'set local role authenticated';
  begin execute p_sql; exception when others then execute 'reset role'; return sqlerrm; end;
  execute 'reset role'; return 'ok';
end $$;
\set A '00000000-0000-0000-0000-0000000000c1'
\set B '00000000-0000-0000-0000-0000000000c2'
\set C '00000000-0000-0000-0000-0000000000c3'
insert into auth.users(id) values (:'A'), (:'B'), (:'C');
insert into public.app_flags(key, enabled) values ('credits_enabled', true) on conflict (key) do update set enabled = true;
insert into public.subscribers(user_id, is_active) values (:'A', true), (:'B', true), (:'C', false) on conflict (user_id) do update set is_active = excluded.is_active;
insert into public.credit_accounts(user_id, paid_credits) values (:'A', 500), (:'B', 500) on conflict (user_id) do update set paid_credits = 500;
insert into public.simulator_cases(id, slug, title, is_published, owner_id, countdown_minutes, intro, truth) values
  ('c1c1c1c1-0000-0000-0000-000000000001','uc-a','A case', false, :'A', 12, '{"t":"a"}', '{"diagnosis":"SECRETDX"}'),
  ('c1c1c1c1-0000-0000-0000-000000000002','draft','Unpublished official', false, null, null, '{"t":"d"}', '{}'),
  ('c1c1c1c1-0000-0000-0000-000000000003','official','Official', true, null, null, '{"t":"o"}', '{}');
insert into public.user_cases(id, user_id, status, mode, topic, difficulty_choice, source, diagnosis, case_id) values
  ('c2c2c2c2-0000-0000-0000-000000000001', :'A', 'ready', 'symptom', 'Epigastric pain', 'intern', 'library', 'SECRETDX', 'c1c1c1c1-0000-0000-0000-000000000001');
insert into public.user_cases(user_id, status, mode, topic, difficulty_choice, source, updated_at) values
  (:'A', 'generating', 'symptom', 'Old stuck', 'intern', 'library', now() - interval '20 minutes');

select pg_temp.ok(pg_temp.try_as(:'A', $q$select public.sim_start_encounter('c1c1c1c1-0000-0000-0000-000000000001')$q$) = 'ok', 'owner can start their own case');
select pg_temp.ok(pg_temp.try_as(:'B', $q$select public.sim_start_encounter('c1c1c1c1-0000-0000-0000-000000000001')$q$) = 'case_not_found', 'another player cannot start it');
select pg_temp.ok(pg_temp.try_as(:'A', $q$select public.sim_start_encounter('c1c1c1c1-0000-0000-0000-000000000002')$q$) = 'case_not_found', 'unpublished official case still cannot be started');
select pg_temp.ok(pg_temp.try_as(:'B', $q$select public.sim_start_encounter('c1c1c1c1-0000-0000-0000-000000000003')$q$) = 'ok', 'published official case starts as before');
select pg_temp.ok(pg_temp.try_as(:'A', 'select * from public.user_cases') like '%permission denied%', 'players cannot read the table (hidden diagnosis)');
select pg_temp.ok(pg_temp.try_as(:'A', format('select public.user_case_gate(%L)', :'A')) like '%permission denied%', 'players cannot call the gate');
select pg_temp.ok(pg_temp.try_as(:'A', 'select public.user_case_library()') like '%permission denied%', 'players cannot call the library lookup');

begin; select set_config('request.jwt.claim.sub', :'A', true); set local role authenticated; select public.get_my_user_cases() as r \gset
commit;
select pg_temp.ok(jsonb_array_length(:'r'::jsonb) = 2 and :'r' not like '%SECRETDX%', 'my cases lists both and never the diagnosis');
select pg_temp.ok(:'r' like '%"failed"%' and :'r' like '%"stopped"%', 'a stuck case shows as failed after 15 minutes');
begin; select set_config('request.jwt.claim.sub', :'B', true); set local role authenticated; select public.get_my_user_cases() as r \gset
commit;
select pg_temp.ok(:'r' = '[]', 'another player sees none of them');

select pg_temp.ok((public.user_case_gate(:'A')->>'allowed')::boolean, 'gate: Pro with credits allowed');
select pg_temp.ok((public.user_case_gate(:'C')->>'pro_required')::boolean, 'gate: free player refused');
select pg_temp.ok(public.user_case_library()->>'store_name' = 'stores/test' and jsonb_array_length(public.user_case_library()->'harrison_ids') = 1, 'library lookup finds store and Harrison');

select pg_temp.ok(pg_temp.try_as(:'A', format($q$insert into storage.objects(bucket_id,name) values ('user-case-pdfs', %L)$q$, :'A' || '/x.pdf')) = 'ok', 'PDF upload to own folder');
select pg_temp.ok(pg_temp.try_as(:'B', format($q$insert into storage.objects(bucket_id,name) values ('user-case-pdfs', %L)$q$, :'A' || '/x.pdf')) like '%row-level security%', 'PDF upload to someone else''s folder refused');
select pg_temp.ok((select not public from storage.buckets where id = 'user-case-pdfs'), 'PDF bucket is private');

select pg_temp.try_as(:'B', $q$select public.delete_user_case('c2c2c2c2-0000-0000-0000-000000000001')$q$);
select pg_temp.ok(exists (select 1 from public.simulator_cases where slug = 'uc-a'), 'another player cannot delete it');
select pg_temp.try_as(:'A', $q$select public.delete_user_case('c2c2c2c2-0000-0000-0000-000000000001')$q$);
select pg_temp.ok(not exists (select 1 from public.simulator_cases where slug = 'uc-a') and exists (select 1 from public.simulator_cases where slug = 'official'), 'owner deletes it; official cases untouched');
do $$ begin raise notice 'USER CASES PASSED'; end $$;
