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
-- Promo codes for Android (Google Play) subscription offers.
--
-- Google Play has no "type a code, get N% off" promo. Instead, the discount is
-- a Play Console subscription offer with eligibility "Developer determined"
-- (tagged rc-ignore-offer so RevenueCat never applies it on its own). The app
-- asks this function whether a code is valid; if so it gets the Play offer id
-- and buys the monthly plan with that offer. iOS uses App Store offer codes and
-- does not touch this.
--
-- Manage codes (SQL editor):
--   insert into public.promo_codes(code, play_offer_id, note) values ('NEWCODE', 'offer-id', 'what it is for');
--   update public.promo_codes set active = false where code = 'CURION50';         -- switch off
--   update public.promo_codes set expires_at = '2027-01-31' where code = 'CURION50';
--   update public.promo_codes set max_redemptions = 500 where code = 'CURION50';
--   select code, count(*) from public.promo_redemptions group by code;             -- usage

create table if not exists public.promo_codes (
  code            text primary key check (code = upper(code) and length(code) between 3 and 40),
  play_offer_id   text not null,          -- Offer ID on the monthly base plan in Play Console
  active          boolean not null default true,
  max_redemptions integer,                -- null = unlimited
  expires_at      timestamptz,            -- null = never
  note            text,
  created_at      timestamptz not null default now()
);

create table if not exists public.promo_redemptions (
  code       text not null references public.promo_codes(code) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  claimed_at timestamptz not null default now(),
  primary key (code, user_id)
);

-- Server-only tables: RLS on, no policies, no grants. Only the function below reads them.
alter table public.promo_codes enable row level security;
alter table public.promo_redemptions enable row level security;
revoke all on public.promo_codes, public.promo_redemptions from anon, authenticated;

-- Validate a code for the signed-in user. Returns
--   {"ok": true,  "code": "...", "offer_id": "..."}
--   {"ok": false, "reason": "sign_in" | "invalid" | "expired" | "used_up" | "already_pro"}
-- One claim per account per code. Claiming again (e.g. after cancelling the
-- Play purchase sheet) just returns the offer again.
create or replace function public.redeem_promo_code(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid  uuid := auth.uid();
  v_code text := upper(btrim(coalesce(p_code, '')));
  r      public.promo_codes%rowtype;
  v_used integer;
begin
  if v_uid is null then
    return jsonb_build_object('ok', false, 'reason', 'sign_in');
  end if;
  if length(v_code) < 3 or length(v_code) > 40 then
    return jsonb_build_object('ok', false, 'reason', 'invalid');
  end if;

  -- Row lock so two people can't both take the last claim of a capped code.
  select * into r from public.promo_codes where code = v_code for update;
  if not found or not r.active then
    return jsonb_build_object('ok', false, 'reason', 'invalid');
  end if;
  if r.expires_at is not null and r.expires_at <= now() then
    return jsonb_build_object('ok', false, 'reason', 'expired');
  end if;
  if public.is_pro(v_uid) then
    return jsonb_build_object('ok', false, 'reason', 'already_pro');
  end if;

  if not exists (select 1 from public.promo_redemptions where code = v_code and user_id = v_uid) then
    if r.max_redemptions is not null then
      select count(*) into v_used from public.promo_redemptions where code = v_code;
      if v_used >= r.max_redemptions then
        return jsonb_build_object('ok', false, 'reason', 'used_up');
      end if;
    end if;
    insert into public.promo_redemptions(code, user_id) values (v_code, v_uid);
  end if;

  return jsonb_build_object('ok', true, 'code', v_code, 'offer_id', r.play_offer_id);
end;
$$;

revoke execute on function public.redeem_promo_code(text) from public, anon;
grant execute on function public.redeem_promo_code(text) to authenticated;

-- The waitlist code: 50% off the first month of the monthly plan.
insert into public.promo_codes(code, play_offer_id, note)
values ('CURION50', 'waitlist-50', 'Waitlist: 50% off first month (monthly plan, Google Play)')
on conflict (code) do nothing;
