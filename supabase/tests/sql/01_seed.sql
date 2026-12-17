-- LOCAL TEST DATA ONLY.
insert into auth.users(id) values
  ('00000000-0000-0000-0000-00000000000a'), ('00000000-0000-0000-0000-00000000000b'), ('00000000-0000-0000-0000-0000000000ad');
insert into public.admins(id) values ('00000000-0000-0000-0000-0000000000ad');
insert into public.simulator_cases(id, slug, title, is_published) values
  ('11111111-1111-1111-1111-111111111111', 'c1', 'Case 1', true);
insert into public.simulator_encounters(id, user_id, case_id) values
  ('aaaaaaaa-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000a', '11111111-1111-1111-1111-111111111111'),
  ('bbbbbbbb-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000b', '11111111-1111-1111-1111-111111111111');
insert into public.simulator_patient_state(encounter_id) values ('aaaaaaaa-0000-0000-0000-00000000000a'), ('bbbbbbbb-0000-0000-0000-00000000000b');
insert into public.simulator_encounter_events(encounter_id, event_type) values ('aaaaaaaa-0000-0000-0000-00000000000a','PHASE'), ('bbbbbbbb-0000-0000-0000-00000000000b','PHASE');
insert into public.simulator_model_calls(encounter_id) values ('aaaaaaaa-0000-0000-0000-00000000000a'), ('bbbbbbbb-0000-0000-0000-00000000000b');
insert into public.simulator_performance(encounter_id, user_id) values ('aaaaaaaa-0000-0000-0000-00000000000a','00000000-0000-0000-0000-00000000000a'), ('bbbbbbbb-0000-0000-0000-00000000000b','00000000-0000-0000-0000-00000000000b');
insert into public.credit_accounts(user_id, paid_credits) values ('00000000-0000-0000-0000-00000000000a', 50), ('00000000-0000-0000-0000-00000000000b', 50);
insert into public.credit_ledger(user_id, kind, paid_delta, ref) values ('00000000-0000-0000-0000-00000000000a','topup',50,'txA'), ('00000000-0000-0000-0000-00000000000b','topup',50,'txB');
insert into public.profiles(user_id, state) values ('00000000-0000-0000-0000-00000000000a','{"xp":1}'), ('00000000-0000-0000-0000-00000000000b','{"xp":2}');
insert into public.subscribers(user_id, is_active) values ('00000000-0000-0000-0000-00000000000a', false), ('00000000-0000-0000-0000-00000000000b', false);
