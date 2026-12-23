-- LOCAL TEST ONLY. 12,000 subscribers, 1.2 million charges over 90 days.
\timing off
begin;
create temp table u as select gen_random_uuid() id, n from generate_series(1, 12000) n;
insert into auth.users(id) select id from u;
insert into public.subscribers(user_id, is_active, expires_at) select id, true, now() + interval '20 days' from u;
insert into public.credit_accounts(user_id, free_credits, free_allowance, free_period_end, plan_phase) select id, 1000 - n % 1001, 1000, now() + interval '9 days', 'paid' from u;
insert into public.credit_ledger(user_id, kind, free_delta, created_at, meta) select id, 'monthly_grant', 1000, now() - m * interval '30 days' - interval '1 hour', '{"phase":"paid","carry":0}' from u, generate_series(0, 2) m;
insert into public.credit_ledger(user_id, kind, free_delta, usd_cost, created_at, meta)
  select id, 'charge', -1, 0.01, now() - random() * interval '90 days', '{"gemini-2.5-flash:in":1000,"tts:elevenlabs:chars":20,"credits":1,"unpaid":0}' from u, generate_series(1, 100);
commit;
vacuum analyze public.credit_ledger;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ad', false), set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000ad"}', false);
\timing on
select 'SCALE 7', public.admin_credit_analytics(7)->'consumed'->>'total';
select 'SCALE 30', public.admin_credit_analytics(30)->'consumed'->>'total';
select 'SCALE 90', public.admin_credit_analytics(90)->'consumed'->>'total', public.admin_credit_analytics(90)->'cycle';
