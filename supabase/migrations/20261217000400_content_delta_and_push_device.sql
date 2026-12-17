-- =============================================================================
-- 20261217000400 — Incremental content sync + faster register_push_device
-- STATUS: PREPARED, NOT APPLIED.
--
-- What this changes:
--   • content: NEW column updated_at (back-filled = created_at for existing
--       rows; then default now() + not null) and a BEFORE UPDATE trigger that bumps it.
--       Payloads are not touched.
--   • NEW function get_cases_delta(p_since) — same rows/stripping as get_cases(),
--       but only those changed since p_since, plus the list of live ids.
--       get_cases() itself is unchanged (old app builds keep using it).
--   • NEW table public.tz_names — a snapshot of pg_timezone_names(name) used for
--       an indexed lookup. register_push_device is rewritten to use it (the old
--       inline scan of pg_timezone_names ran on every call and was slow); unknown names
--       fall back to the exact old check, so accepted values are identical.
-- =============================================================================

alter table public.content add column if not exists updated_at timestamptz;
update public.content set updated_at = created_at where updated_at is null;
alter table public.content alter column updated_at set default now();
alter table public.content alter column updated_at set not null;

create or replace function public._touch_updated_at()
returns trigger language plpgsql set search_path = public as $$
begin new.updated_at := now(); return new; end $$;

drop trigger if exists content_touch_updated_at on public.content;
create trigger content_touch_updated_at before update on public.content
  for each row execute function public._touch_updated_at();

create index if not exists content_updated_at_idx on public.content (updated_at) where kind <> 'mcq';

-- Rows changed since p_since (a 2-minute overlap absorbs commit-time skew; the app
-- simply re-applies a few rows). `ids` lets the app drop deleted rows.
create or replace function public.get_cases_delta(p_since timestamptz default null)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'server_time', now(),
    'ids', coalesce((select jsonb_agg(c.id order by c.created_at)
                       from public.content c where c.kind <> 'mcq'), '[]'::jsonb),
    'changed', coalesce((select jsonb_agg(jsonb_build_object(
                                 'id', c.id, 'kind', c.kind, 'payload', public.strip_answers(c.payload))
                               order by c.created_at)
                           from public.content c
                          where c.kind <> 'mcq'
                            and (p_since is null or c.updated_at > p_since - interval '2 minutes')), '[]'::jsonb));
$$;
revoke all on function public.get_cases_delta(timestamptz) from public;
grant execute on function public.get_cases_delta(timestamptz) to anon, authenticated, service_role;

-- ---- register_push_device ------------------------------------------------------
create table if not exists public.tz_names (name text primary key);
insert into public.tz_names (name) select name from pg_timezone_names on conflict do nothing;
alter table public.tz_names enable row level security;
revoke all on table public.tz_names from anon, authenticated;

create or replace function public.register_push_device(p_token text, p_timezone text, p_platform text)
returns void language plpgsql security definer set search_path = public as $$
declare v_tz text;
begin
  if coalesce(nullif(trim(p_token), ''), '') = '' or length(p_token) > 4096 then return; end if;
  select name into v_tz from public.tz_names where name = p_timezone;
  if v_tz is null and p_timezone is not null and length(p_timezone) <= 64 then
    -- Not in the snapshot (e.g. newer tzdata): exact old behaviour, rare slow path.
    select name into v_tz from pg_timezone_names where name = p_timezone;
  end if;
  insert into public.devices (apns_token, timezone, platform, user_id, updated_at)
  values (p_token, v_tz, case when p_platform = 'android' then 'android' else 'ios' end, auth.uid(), now())
  on conflict (apns_token) do update
    set timezone   = excluded.timezone,
        platform   = excluded.platform,
        user_id    = coalesce(excluded.user_id, public.devices.user_id),
        updated_at = now();
end $$;
-- (CREATE OR REPLACE keeps the existing grants: anon + authenticated may call it, as today.)

-- ---- DOWN (manual) ------------------------------------------------------------
-- Restore the previous register_push_device body from supabase/push_android.sql (or pg history),
-- then: drop table if exists public.tz_names; drop function if exists public.get_cases_delta(timestamptz);
-- drop trigger if exists content_touch_updated_at on public.content; drop function if exists public._touch_updated_at();
-- drop index if exists public.content_updated_at_idx; alter table public.content drop column if exists updated_at;
