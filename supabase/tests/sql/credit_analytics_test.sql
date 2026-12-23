-- LOCAL TEST ONLY. Credit Analytics (20261224000100). Every charge goes through the real credits_charge().
create or replace function pg_temp.ok(c boolean, what text) returns void language plpgsql as $$
begin if c is not true then raise exception 'FAIL: %', what; end if; raise notice 'pass: %', what; end $$;
create or replace function pg_temp.uid(n int) returns uuid language sql as $$ select ('00000000-0000-0000-0001-' || lpad(n::text, 12, '0'))::uuid $$;
create or replace function pg_temp.stats(d int) returns jsonb language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ad', true);
      perform set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000ad"}', true);
      return public.admin_credit_analytics(d); end $$;
-- A subscriber whose month began `ago` and who then used `used` credits.
create or replace function pg_temp.sub(n int, ago interval, used numeric, phase text default 'paid', expires timestamptz default now() + interval '20 days',
  active boolean default true) returns void language plpgsql as $$
declare g numeric := case phase when 'trial' then 100 else 1000 end;
begin
  insert into auth.users(id) values (pg_temp.uid(n));
  insert into public.subscribers(user_id, is_active, expires_at) values (pg_temp.uid(n), active, expires);
  insert into public.credit_accounts(user_id, free_credits, free_allowance, free_period_end, plan_phase)
    values (pg_temp.uid(n), g, g, now() - ago + interval '1 month', phase);
  insert into public.credit_ledger(user_id, kind, free_delta, created_at, meta)
    -- as it was written then: before the ×10 change a month was 100 credits
    values (pg_temp.uid(n), 'monthly_grant', g / case when now() - ago < '2026-12-06 07:34:47+00' then 10 else 1 end, now() - ago, jsonb_build_object('phase', phase, 'carry', 0));
  if used > 0 then perform public.credits_charge(pg_temp.uid(n), used / 100, 'sim_voice', null, '{"tts:elevenlabs:chars": 10}'); end if;
end $$;

begin;
insert into public.app_flags(key, enabled) values ('credits_enabled', true) on conflict (key) do update set enabled = true;
delete from public.credit_ledger; delete from public.credit_accounts; delete from public.subscribers;
insert into public.ai_price_list(key, usd) values ('gemini-2.5-flash:in', 0.0000003), ('gemini-2.5-flash:out', 0.0000025),
  ('tts:elevenlabs', 0.0000476), ('stt:elevenlabs', 0.0000728), ('image:default', 0.011), ('default:in', 0.0000003),
  ('default:out', 0.0000025), ('tts:default', 0.0000476), ('stt:default', 0.0000728) on conflict (key) do update set usd = excluded.usd;

select pg_temp.ok((pg_temp.stats(30)->'consumed'->>'total')::numeric = 0 and (pg_temp.stats(30)->'cycle'->>'inactive')::int = 0, 'an empty ledger gives zeros');

-- Categories: every boundary, different start dates, paying subscribers only.
select pg_temp.sub(1, '1 day', 0), pg_temp.sub(2, '10 days', 1), pg_temp.sub(3, '29 days', 199), pg_temp.sub(4, '3 days', 200),
       pg_temp.sub(5, '20 days', 495), pg_temp.sub(6, '12 days', 500), pg_temp.sub(7, '2 days', 795), pg_temp.sub(8, '5 days', 800), pg_temp.sub(9, '28 days', 1000);
select pg_temp.sub(10, '2 days', 90, 'trial'), pg_temp.sub(11, '2 days', 900, 'paid', null);                    -- trial, granted access
insert into auth.users(id) values (pg_temp.uid(12)), (pg_temp.uid(13)), (pg_temp.uid(14));
insert into public.subscribers(user_id, is_active, expires_at) values (pg_temp.uid(12), true, now() + interval '9 days'),  -- never opened the app since
  (pg_temp.uid(13), false, now() + interval '9 days'), (pg_temp.uid(14), true, now() - interval '1 day');                  -- paused, expired
select pg_temp.ok(pg_temp.stats(30)->'cycle' @> '{"inactive":2,"light":2,"moderate":2,"active":2,"heavy":2}', 'categories at 0, 0.1, 19.9, 20, 49.5, 50, 79.5, 80 and 100 %');
select pg_temp.ok(pg_temp.stats(30)->'subscribers' = '{"paying":10,"trial":1,"granted":1}', 'paused and expired are not subscribers; trial and granted are separate');
select pg_temp.ok((select (c->>'heavy')::int + (c->>'active')::int + (c->>'moderate')::int + (c->>'light')::int + (c->>'inactive')::int = 10 from (select pg_temp.stats(7)->'cycle' c) x), 'each subscriber is in exactly one category');
select pg_temp.ok(pg_temp.stats(7)->'cycle' = pg_temp.stats(90)->'cycle', 'the period selector never changes the billing-cycle figures');
select pg_temp.ok((pg_temp.stats(30)->'cycle'->>'used')::numeric = 3990 and (pg_temp.stats(30)->'cycle'->>'allocated')::numeric = 10000, 'cycle totals');
-- A month that ended without a visit counts as a new, unused one.
update public.credit_accounts set free_period_end = now() - interval '1 hour' where user_id = pg_temp.uid(9);
select pg_temp.ok(pg_temp.stats(30)->'cycle' @> '{"inactive":3,"heavy":1}', 'a renewed month starts at 0 % before the app is opened');

-- Rolling window: exactly days × 24 h.
select pg_temp.ok((pg_temp.stats(7)->'consumed'->>'total')::numeric = 4980, 'all charges just made are in the last 7 days');
update public.credit_ledger set created_at = now() - interval '7 days' - interval '1 second' where user_id = pg_temp.uid(8) and kind = 'charge';
update public.credit_ledger set created_at = now() - interval '7 days' + interval '1 second' where user_id = pg_temp.uid(7) and kind = 'charge';
select pg_temp.ok((pg_temp.stats(7)->'consumed'->>'total')::numeric = 4180 and (pg_temp.stats(30)->'consumed'->>'total')::numeric = 4980, '7 days ends at 168 hours, not at midnight');
select pg_temp.ok((select (c->>'paying')::numeric + (c->>'trial')::numeric + (c->>'granted')::numeric + (c->>'ended')::numeric = (c->>'total')::numeric from (select pg_temp.stats(30)->'consumed' c) x), 'the groups add up to the total');
select pg_temp.ok((pg_temp.stats(7)->'allocated'->>'total')::numeric = 5100, 'allocated in 7 days: months that began in them, not subscribers x 1,000');
select pg_temp.ok((pg_temp.stats(30)->'allocated'->>'total')::numeric = 10100 and (pg_temp.stats(30)->'allocated'->>'trial')::numeric = 100, 'allocated in 30 days');

-- Allocations that aren't: the month a trial replaces, and carried-over leftovers. Old units.
insert into auth.users(id) values (pg_temp.uid(20)), (pg_temp.uid(21)), (pg_temp.uid(22));
insert into public.subscribers(user_id, is_active, expires_at) values (pg_temp.uid(20), true, now() + interval '7 days');
select public.credits_on_subscription(pg_temp.uid(20), 'ev-trial', true, 100, now() + interval '7 days');
select pg_temp.ok((select count(*) from public.credit_ledger where user_id = pg_temp.uid(20) and kind = 'monthly_grant') = 2, 'the live function does write two grants for a trial');
select pg_temp.ok((pg_temp.stats(30)->'allocated'->>'total')::numeric = 10200, 'only the 100 trial credits count');
insert into public.credit_ledger(user_id, kind, free_delta, meta) values (pg_temp.uid(21), 'monthly_grant', 1008, '{"phase":"paid","carry":8}');
select pg_temp.ok((pg_temp.stats(30)->'allocated'->>'total')::numeric = 11200, 'carried-over credits are not a new allocation');
insert into public.credit_ledger(user_id, kind, paid_delta, ref) values (pg_temp.uid(21), 'topup', 500, 'tx-9');
insert into public.credit_ledger(user_id, kind, paid_delta) values (pg_temp.uid(21), 'adjust', 25);
select pg_temp.ok((pg_temp.stats(30)->'allocated'->>'total')::numeric = 11200 and pg_temp.stats(30)->'topups' = '{"count":1,"credits":500}'
  and (pg_temp.stats(30)->>'adjustments')::numeric = 25 and (pg_temp.stats(30)->'consumed'->>'total')::numeric = 4980, 'top-ups and refunds are neither allocated nor consumed');

-- Providers: the split of one charge, by cost.
delete from public.credit_ledger where kind = 'charge';
insert into public.credit_accounts(user_id, paid_credits) values (pg_temp.uid(21), 1000);
select public.credits_charge(pg_temp.uid(21), 0.04, 'amc_station', 'a:1', '{"gemini-2.5-flash:in":100000,"tts:elevenlabs:chars":210.084}');  -- $0.03 + $0.01
select pg_temp.ok((select round(gemini_credits, 2) = 3 and round(elevenlabs_credits, 2) = 1 and openai_credits = 0 and paid_delta = -4 from public.credit_ledger where ref = 'a:1'), 'one charge across two providers is split by cost');
select public.credits_charge(pg_temp.uid(21), 0.011, 'image', 'i1', '{"image:gpt-image-2.6-flare":1}'), public.credits_charge(pg_temp.uid(21), 0.02, 'x', 'u1', '{"stt:deepgram:sec":5}'),
       public.credits_charge(pg_temp.uid(21), 0.03, 'x', 'u2', null), public.credits_charge(pg_temp.uid(21), 0.03, 'x', 'u3', '{"gemini-2.5-flash:in":"broken"}');
select pg_temp.ok(pg_temp.stats(30)->'providers' = '{"gemini":3.00,"elevenlabs":1.00,"openai":1.10,"other":8.00}', 'unknown, missing or broken details go to Other, never lost');
select pg_temp.ok((select (free_credits + paid_credits) = 986.9 from public.credit_accounts where user_id = pg_temp.uid(21)), 'balances change exactly as before');
insert into public.credit_accounts(user_id, paid_credits) values (pg_temp.uid(22), 1);
select public.credits_charge(pg_temp.uid(22), 0.05, 'x', 'poor', '{"image:gpt-image-1":1}');
select pg_temp.ok((select openai_credits = 1 from public.credit_ledger where ref = 'poor'), 'only credits really taken are counted when the balance runs out');
select pg_temp.ok(public._credit_provider('gpt-4o-mini:in') = 'openai' and public._credit_provider('gemini-3.8-flash:out') = 'gemini' and public._credit_provider('image:gemini-2.5-flash-image') = 'gemini'
  and public._credit_provider('stt:elevenlabs:sec') = 'elevenlabs' and public._credit_provider('stt:deepgram:sec') = 'other', 'provider names');

-- Access.
do $$ begin
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', true);
  perform set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-00000000000a"}', true);
  perform public.admin_credit_analytics(30); raise exception 'FAIL: a player can read it';
exception when insufficient_privilege then raise notice 'pass: a signed-in player is refused'; end $$;
select pg_temp.ok(not has_function_privilege('anon', 'public.admin_credit_analytics(int)', 'execute'), 'signed-out visitors cannot call it');
do $$ begin perform pg_temp.stats(31); raise exception 'FAIL: 31 days'; exception when raise_exception then
  if sqlerrm like 'FAIL%' then raise; end if; raise notice 'pass: only 7, 30 or 90 days'; end $$;
rollback;
\echo CREDIT ANALYTICS PASSED
