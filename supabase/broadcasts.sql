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
-- =============================================================================
-- Curion — admin broadcasts (custom push, "app updated" push, rate-us banner)
--
-- • devices: now holds BOTH platforms. `apns_token` keeps its name for
--   compatibility, but on Android rows it holds the FCM registration token.
--   `user_id` lets the admin send a test to their own devices first.
-- • broadcasts: one row per admin send (audit log + rate-us trigger).
--   Clients never read the table; they call latest_rate_us().
-- • Only the `send-push` edge function (service role) writes here.
--
-- Safe to re-run. Non-breaking: the existing 2-arg register_device() keeps
-- working for iOS builds already in the store.
-- =============================================================================
begin;

-- ---- devices ---------------------------------------------------------------
alter table public.devices add column if not exists platform   text not null default 'ios';
alter table public.devices add column if not exists user_id    uuid references auth.users(id) on delete set null;
alter table public.devices add column if not exists updated_at timestamptz not null default now();
do $$ begin
  alter table public.devices add constraint devices_platform_chk check (platform in ('ios','android'));
exception when duplicate_object then null; end $$;
create index if not exists devices_user_idx on public.devices (user_id) where user_id is not null;

comment on column public.devices.apns_token is
  'Push token: APNs device token (platform=ios) or FCM registration token (platform=android).';

-- Upsert a device. Same validation as before (real IANA zone or NULL, non-empty
-- token). Records the signed-in user (if any) so admins can test on their own phone.
create or replace function public.register_push_device(p_token text, p_timezone text, p_platform text)
returns void language sql security definer set search_path = public as $$
  insert into public.devices (apns_token, timezone, platform, user_id, updated_at)
  select
    p_token,
    (select name from pg_timezone_names where name = p_timezone),
    case when p_platform = 'android' then 'android' else 'ios' end,
    auth.uid(),
    now()
  where coalesce(nullif(trim(p_token), ''), '') <> ''
    and length(p_token) <= 4096
  on conflict (apns_token) do update
    set timezone   = excluded.timezone,
        platform   = excluded.platform,
        user_id    = coalesce(excluded.user_id, public.devices.user_id),
        updated_at = now();
$$;
revoke execute on function public.register_push_device(text, text, text) from public;
grant  execute on function public.register_push_device(text, text, text) to anon, authenticated;

-- Old iOS builds call the 2-arg version → route through the new one.
create or replace function public.register_device(p_token text, p_timezone text)
returns void language sql security definer set search_path = public as $$
  select public.register_push_device(p_token, p_timezone, 'ios');
$$;
grant execute on function public.register_device(text, text) to anon, authenticated;

-- ---- broadcasts --------------------------------------------------------------
create table if not exists public.broadcasts (
  id          uuid primary key default gen_random_uuid(),
  kind        text not null check (kind in ('custom','update','rate_us')),
  title       text,
  body        text,
  test_only   boolean not null default false,
  created_by  uuid references auth.users(id) on delete set null,
  created_at  timestamptz not null default now(),
  sent        integer not null default 0,
  failed      integer not null default 0,
  removed     integer not null default 0   -- dead tokens cleaned up
);
alter table public.broadcasts enable row level security;

-- Admins may read the history (Admin app ▸ Notifications). No client writes.
drop policy if exists "broadcasts admins read" on public.broadcasts;
create policy "broadcasts admins read" on public.broadcasts for select to authenticated
  using (exists (select 1 from public.admins a where a.id = (select auth.uid())));

-- The newest rate-us broadcast (not test-only). Each device shows the banner
-- once per id. Returns NULL when there is none.
create or replace function public.latest_rate_us()
returns uuid language sql stable security definer set search_path = public as $$
  select id from public.broadcasts
   where kind = 'rate_us' and not test_only
   order by created_at desc limit 1;
$$;
revoke execute on function public.latest_rate_us() from public;
grant  execute on function public.latest_rate_us() to anon, authenticated;

commit;
