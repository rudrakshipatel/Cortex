\set ON_ERROR_STOP on
\set admin '44444444-0000-0000-0000-00000000000a'
\set player '44444444-0000-0000-0000-00000000000b'
create or replace function pg_temp.ok(c boolean, n text) returns void language plpgsql as $$
begin if c is not true then raise exception 'FAIL: %', n; end if; raise notice 'pass: %', n; end $$;
create or replace function pg_temp.try_as(u text, q text) returns text language plpgsql as $$
declare n bigint; begin
  perform set_config('request.jwt.claim.sub', u, true); perform set_config('request.jwt.claims', json_build_object('sub', u, 'role','authenticated')::text, true);
  set local role authenticated; execute q; get diagnostics n = row_count; reset role; return n::text;
exception when others then reset role; return sqlerrm; end $$;
insert into auth.users(id) values (:'admin'), (:'player') on conflict do nothing;
insert into public.admins(id) values (:'admin') on conflict do nothing;
insert into public.simulator_cases(id, slug, title, is_published, intro, truth) values
  ('d1d1d1d1-0000-0000-0000-000000000001','vid-1','Has a video', true, '{}', '{}');
insert into public.simulator_case_videos(case_id, object_key, bytes, duration_seconds) values
  ('d1d1d1d1-0000-0000-0000-000000000001', 'cases/x/y.mp4', 100, 60);
select pg_temp.ok(pg_temp.try_as(:'admin', 'select * from public.simulator_case_videos') = '1', 'admin sees which cases have a video');
select pg_temp.ok(pg_temp.try_as(:'player', 'select * from public.simulator_case_videos') = '0', 'player sees no rows');
select pg_temp.ok(pg_temp.try_as(:'player', $q$delete from public.simulator_case_videos$q$) like '%permission denied%', 'player cannot delete');
select pg_temp.ok(pg_temp.try_as(:'admin', $q$update public.simulator_case_videos set object_key='z'$q$) like '%permission denied%', 'even an admin writes only through the function');
select pg_temp.ok(not has_table_privilege('anon', 'public.simulator_case_videos', 'select'), 'signed-out visitors have no access');
update public.simulator_cases set title = 'Edited' where slug = 'vid-1';
select pg_temp.ok((select count(*) from public.simulator_case_videos) = 1, 'editing the case keeps its video');
delete from public.simulator_cases where slug = 'vid-1';
select pg_temp.ok((select count(*) from public.simulator_case_videos) = 0, 'deleting the case drops the row');
do $$ begin raise notice 'CASE VIDEOS PASSED'; end $$;
