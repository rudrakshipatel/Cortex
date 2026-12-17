-- =============================================================================
-- 20261217000800 — profile sync v2: recent-version history, sync-metadata
--                  preservation, recovery copies
-- STATUS: PREPARED, NOT APPLIED. Apply after 20261217000700.
-- Spec: docs/production-readiness/PROFILE_SYNC.md (v2, §4–§6).
--
-- A. profile_history: the previous state of a profile is kept on every update
--    (last 10 versions per user, none older than 180 days). A device upgrading
--    from an old app build has no record of what it last uploaded; the client
--    looks for the newest kept version its local profile has fully absorbed and
--    merges from there instead of guessing (profile_merge_candidates()).
-- B. Sync metadata: old app builds rewrite the whole profile and drop keys they
--    don't know. `_sync` (per-device save ids) and `_awards` (once-only rewards)
--    are kept from the stored profile when an incoming write lacks them.
-- C. profile_recovery: when a first sync could not find a certain base, the app
--    uploads its pre-merge local profile here (own rows only), so support can
--    restore anything a merge might have undercounted. Nothing reads it
--    automatically.
--
-- Existing data: no row is rewritten. New tables start empty.
-- Storage: ≤ 10 rows × (profile size, a few KB) per active user.
-- Idempotent: safe to re-run.
-- =============================================================================

-- ---- A. history --------------------------------------------------------------
create table if not exists public.profile_history (
  user_id   uuid        not null references auth.users(id) on delete cascade,
  version   bigint      not null,
  state     jsonb       not null,
  saved_at  timestamptz not null default now(),
  primary key (user_id, version)
);
alter table public.profile_history enable row level security;
drop policy if exists "own profile history read" on public.profile_history;
create policy "own profile history read" on public.profile_history
  for select to authenticated using (user_id = (select auth.uid()));
revoke all on public.profile_history from anon;
revoke insert, update, delete on public.profile_history from authenticated;

create or replace function public._profiles_keep_history()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.state is distinct from new.state then
    insert into public.profile_history (user_id, version, state)
    values (old.user_id, old.version, old.state)
    on conflict (user_id, version) do nothing;
    delete from public.profile_history h
     where h.user_id = old.user_id
       and (h.version <= new.version - 11 or h.saved_at < now() - interval '180 days');
  end if;
  return null;
exception when others then
  raise warning 'profile history not kept for %: %', old.user_id, sqlerrm;   -- never blocks a save
  return null;
end $$;

drop trigger if exists profiles_keep_history on public.profiles;
create trigger profiles_keep_history after update on public.profiles
  for each row execute function public._profiles_keep_history();

-- Newest first; own rows only (invoker rights → RLS).
create or replace function public.profile_merge_candidates(p_limit int default 10)
returns jsonb language sql stable security invoker set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('version', version, 'state', state) order by version desc), '[]'::jsonb)
  from (select version, state from public.profile_history
         where user_id = auth.uid()
         order by version desc limit greatest(1, least(coalesce(p_limit, 10), 10))) h;
$$;

-- ---- B. keep sync metadata an old build dropped ------------------------------
-- Runs before profiles_before_write (BEFORE triggers fire in name order).
create or replace function public._profiles_keep_sync_meta()
returns trigger language plpgsql security definer set search_path = public as $$
declare k text;
begin
  if jsonb_typeof(old.state) = 'object' and jsonb_typeof(new.state) = 'object' then
    foreach k in array array['_sync', '_awards'] loop
      if not (new.state ? k) and (old.state ? k) then
        new.state := new.state || jsonb_build_object(k, old.state -> k);
      end if;
    end loop;
  end if;
  return new;
exception when others then
  raise warning 'sync metadata not kept for %: %', old.user_id, sqlerrm;
  return new;
end $$;

drop trigger if exists profiles_aa_keep_sync_meta on public.profiles;
create trigger profiles_aa_keep_sync_meta before update on public.profiles
  for each row execute function public._profiles_keep_sync_meta();

-- ---- C. recovery copies --------------------------------------------------------
create table if not exists public.profile_recovery (
  id           bigint generated always as identity primary key,
  user_id      uuid        not null default auth.uid() references auth.users(id) on delete cascade,
  created_at   timestamptz not null default now(),
  reason       text        not null check (length(reason) <= 64),
  client       text        check (length(client) <= 64),
  local_state  jsonb       not null check (pg_column_size(local_state) <= 262144),
  server_state jsonb       check (pg_column_size(server_state) <= 262144),
  shortfall    jsonb       check (pg_column_size(shortfall) <= 16384)
);
create index if not exists profile_recovery_user_idx on public.profile_recovery (user_id, created_at desc);
alter table public.profile_recovery enable row level security;
drop policy if exists "own recovery insert" on public.profile_recovery;
create policy "own recovery insert" on public.profile_recovery
  for insert to authenticated with check (user_id = (select auth.uid()));
drop policy if exists "own recovery read" on public.profile_recovery;
create policy "own recovery read" on public.profile_recovery
  for select to authenticated using (user_id = (select auth.uid()));
revoke all on public.profile_recovery from anon;
revoke update, delete on public.profile_recovery from authenticated;

-- At most 20 recovery copies per user per day (it is written once per device upgrade).
create or replace function public._profile_recovery_cap()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from public.profile_recovery
       where user_id = new.user_id and created_at > now() - interval '1 day') >= 20 then
    raise exception 'recovery_limit' using errcode = 'P0001';
  end if;
  return new;
end $$;
drop trigger if exists profile_recovery_cap on public.profile_recovery;
create trigger profile_recovery_cap before insert on public.profile_recovery
  for each row execute function public._profile_recovery_cap();

revoke all on function public._profiles_keep_history() from public, anon, authenticated;
revoke all on function public._profiles_keep_sync_meta() from public, anon, authenticated;
revoke all on function public._profile_recovery_cap() from public, anon, authenticated;
revoke all on function public.profile_merge_candidates(int) from public, anon;
grant execute on function public.profile_merge_candidates(int) to authenticated, service_role;
grant select on public.profile_history to authenticated;
grant select, insert on public.profile_recovery to authenticated;

-- -----------------------------------------------------------------------------
-- DOWN (manual). Apps fall back on their own: candidates 404 → no history used;
-- recovery insert 404 → the copy stays on the device.
--   drop trigger if exists profiles_keep_history on public.profiles;
--   drop trigger if exists profiles_aa_keep_sync_meta on public.profiles;
--   drop function if exists public.profile_merge_candidates(int);
--   drop function if exists public._profiles_keep_history();
--   drop function if exists public._profiles_keep_sync_meta();
--   -- keep profile_recovery (it may hold copies support still needs); to remove:
--   -- drop table public.profile_recovery; drop function public._profile_recovery_cap();
--   drop table if exists public.profile_history;
-- -----------------------------------------------------------------------------
