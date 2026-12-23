-- 2026-12-23 (later): SUPERSEDED — get_amc_stations is now defined by
-- 20261223000200_amc_insights_and_free_station.sql (adds is_free). Do NOT apply
-- this file to production by itself: it would drop is_free from the station list.
-- A station's patient character is fixed when it is saved (patient.cast,
-- "patient-N"; user rule 2026-12-21). Players need it, so the client-safe
-- station list now passes patient.cast through. Same function as
-- 20261220000100_amc_exam_mode.sql otherwise. Idempotent.
-- 2026-12-23: also passes the mark-sheet domain keys, identical to
-- 20261223000100_amc_station_domains.sql (APPLIED), so applying this later can't drop them.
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
                                    'sex', s.patient->'sex', 'avatar', s.patient->'avatar',
                                    'cast', s.patient->'cast'),
      'domains', coalesce((select jsonb_agg(d->'key')
                             from jsonb_array_elements(
                               case when jsonb_typeof(s.marking->'domains') = 'array'
                                    then s.marking->'domains' else '[]'::jsonb end) d
                            where jsonb_typeof(d->'key') = 'string'), '[]'::jsonb),
      'is_published', s.is_published)
      order by s.created_at desc)
    from public.amc_stations s
    where s.is_published or v_admin), '[]'::jsonb);
end $$;
revoke all on function public.get_amc_stations() from public, anon;
grant execute on function public.get_amc_stations() to authenticated;
