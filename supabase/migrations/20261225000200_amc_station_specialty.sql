-- =============================================================================
-- Curion — AMC exam mode: specialty buckets inside each discipline.
-- STATUS: APPLIED to production 2026-12-26 (owner approved).
--
-- 1. amc_stations.specialty — e.g. 'Cardiology' (optional; without one the app
--    shows the station in the discipline's general bucket).
-- 2. get_amc_stations() — also returns specialty (identical otherwise).
--
-- Additive only: apps that don't know the field ignore it.
-- =============================================================================

alter table public.amc_stations
  add column if not exists specialty text
  check (specialty is null or char_length(specialty) between 1 and 60);

create or replace function public.get_amc_stations()
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_admin boolean := exists (select 1 from public.admins a where a.id = auth.uid());
begin
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', s.id, 'slug', s.slug, 'title', s.title,
      'discipline', s.discipline, 'specialty', s.specialty, 'main_focus', s.main_focus,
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
      'is_free', s.is_free,
      'is_published', s.is_published)
      order by s.created_at desc)
    from public.amc_stations s
    where s.is_published or v_admin), '[]'::jsonb);
end $$;
revoke all on function public.get_amc_stations() from public, anon;
grant execute on function public.get_amc_stations() to authenticated;
