-- The marking screen shows the domains a station is scored on (e.g. approach,
-- history, diagnosis). Players need just the domain KEYS from the mark sheet —
-- never the key steps, checklists or descriptions, which stay server-only.
-- Same function as 20261221000100_amc_station_cast.sql (keeps patient.cast)
-- plus 'domains'. Safe to apply before or after that one. Idempotent.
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
