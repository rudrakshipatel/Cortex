-- =============================================================================
-- Curion — AMC migraine station (AMC_MED_HEADACHE_MIGRAINE_01): part 2 is now
-- told to the PATIENT, not the examiner (admin's request, 2026-12-23).
--   • task 2 (Diagnosis & differentials): talks to / answered by / shows the patient
--   • the three marking / aim phrases that said "to the examiner" now say the patient
-- Content only; no schema change. Applied directly to production 2026-12-23.
-- =============================================================================

update public.amc_stations
set tasks = jsonb_set(tasks, '{1}', (tasks->1) || jsonb_build_object(
      'talks_to', 'patient', 'who_answers', 'patient', 'on_screen', 'patient',
      'instruction', 'Explain your most likely diagnosis and the differentials to the patient, with your reasons.')),
    marking = replace(replace(replace(marking::text,
      'Presented the correct provisional diagnosis of migraine with aura and supported it with patient-specific history points to the examiner.',
      'Explained the correct provisional diagnosis of migraine with aura to the patient and supported it with points from her history.'),
      'complete the history within 6 minutes and transition to examiner presentation',
      'complete the history within 6 minutes and move on to explaining the diagnosis to the patient'),
      'between patient history and examiner tasks',
      'between the history and explaining the diagnosis to the patient')::jsonb,
    examiner = replace(examiner::text,
      'and articulate a sensible differential diagnosis to the examiner',
      'and explain the most likely diagnosis and a sensible differential diagnosis to the patient')::jsonb
where slug = 'AMC_MED_HEADACHE_MIGRAINE_01'
  and tasks->1->>'type' = 'diagnosis';

-- (2026-12-23, later) who_answers then set to nobody: the patient only listens.
-- DOWN: set task 2 back to talks_to/on_screen 'examiner', who_answers 'nobody',
-- instruction 'Tell the examiner your most likely diagnosis and differentials, with reasons.'
-- and reverse the three replace() calls.
