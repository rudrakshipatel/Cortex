-- Curion — AMC migraine station: in part 2 (Diagnosis & differentials, told to
-- the patient) the patient only listens — no replies, no reactions (2026-12-23).
-- Content only. Applied directly to production 2026-12-23.
update public.amc_stations
set tasks = jsonb_set(tasks, '{1,who_answers}', '"nobody"')
where slug = 'AMC_MED_HEADACHE_MIGRAINE_01'
  and tasks->1->>'type' = 'diagnosis'
  and tasks->1->>'talks_to' = 'patient';
-- DOWN: set tasks->1->who_answers back to 'patient'.
