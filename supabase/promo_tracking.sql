-- ============================================================================
-- ⚠️  HISTORICAL SETUP SCRIPT — DO NOT RE-RUN AGAINST PRODUCTION  (marked 2026-12-17)
-- This file is kept as a record of how the schema was first built. It is already
-- applied to the live project, and later changes (security_hardening.sql, the
-- live credit/simulator function bodies, and supabase/migrations/*) have moved on
-- from it. Re-running it would silently REVERT those changes (e.g. re-grant
-- functions to anon, restore old function bodies, re-open policies).
-- All new schema changes go in supabase/migrations/ — see
-- docs/production-readiness/MIGRATIONS.md.
-- ============================================================================
-- Waitlist promo: GETCURION50 (50% off the first month of the monthly plan),
-- redeemable 10 Dec 2026 → 10 Jan 2027, unlimited uses. Run after promo_codes.sql.
--
-- Android: the app checks the code with redeem_promo_code() and buys the Play
-- offer "curion-50-first-month" (Developer-determined) on base plan "monthly".
-- iOS: App Store custom offer code GETCURION50 (set up in App Store Connect).
--
-- Who used it (both stores) is recorded by the revenuecat-webhook into
-- promo_purchases. Reports:
--   select * from public.promo_uses;      -- paid purchases with the code (iOS + Android)
--   select * from public.promo_claims;    -- Android: entered the code in the app (bought or not)

-- 1. The code ------------------------------------------------------------------
delete from public.promo_codes c
 where c.code = 'CURION50'
   and not exists (select 1 from public.promo_redemptions r where r.code = c.code);

insert into public.promo_codes(code, play_offer_id, max_redemptions, expires_at, note)
values ('GETCURION50', 'curion-50-first-month', null, '2027-01-10 00:00:00+00',
        'Waitlist: 50% off first month, monthly plan. Matches the Play offer end (10 Jan 2027 00:00 UTC).')
on conflict (code) do update
   set play_offer_id = excluded.play_offer_id,
       max_redemptions = excluded.max_redemptions,
       expires_at = excluded.expires_at,
       active = true,
       note = excluded.note;

-- 2. Purchases made with a promo (written only by revenuecat-webhook) ------------
create table if not exists public.promo_purchases (
  id               bigint generated always as identity primary key,
  user_id          uuid references auth.users(id) on delete set null,
  platform         text not null check (platform in ('ios', 'android')),
  code             text not null,            -- GETCURION50 (iOS: the code / offer name Apple reports)
  store_offer      text,                     -- raw offer value from the store, if any
  product_id       text,
  period_type      text,                     -- INTRO for the discounted first month
  price            numeric,                  -- USD, as RevenueCat reports
  price_local      numeric,
  currency         text,
  transaction_id   text,
  rc_event_id      text,
  purchased_at     timestamptz,
  recorded_at      timestamptz not null default now(),
  unique (user_id, code, platform)            -- one row per person per code (renewals don't add rows)
);
create index if not exists promo_purchases_code_idx on public.promo_purchases(code);

alter table public.promo_purchases enable row level security;
revoke all on public.promo_purchases from anon, authenticated;

-- 3. Readable reports (dashboard / SQL editor only) ------------------------------
create or replace view public.promo_uses with (security_invoker = true) as
select p.purchased_at, p.platform, p.code, u.email, p.user_id,
       p.price as price_usd, p.price_local, p.currency, p.product_id, p.transaction_id
  from public.promo_purchases p
  left join auth.users u on u.id = p.user_id
 order by p.purchased_at desc nulls last;

create or replace view public.promo_claims with (security_invoker = true) as
select r.claimed_at, r.code, u.email, r.user_id,
       exists (select 1 from public.promo_purchases p
                where p.user_id = r.user_id and p.code = r.code) as purchased
  from public.promo_redemptions r
  left join auth.users u on u.id = r.user_id
 order by r.claimed_at desc;

revoke all on public.promo_uses, public.promo_claims from anon, authenticated;
