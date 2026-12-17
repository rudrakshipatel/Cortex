-- =============================================================================
-- 20261217000300 — RevenueCat webhook ordering/dedupe + referral reward claim
-- STATUS: PREPARED, NOT APPLIED.
--
-- What this changes:
--   • NEW table public.rc_webhook_events (one row per RevenueCat event id)
--   • subscribers: NEW nullable column last_event_at (existing rows NULL → the next
--       event for that user is applied exactly as today)
--   • referral_rewards: NEW column status text not null default 'granted'
--       (every existing row becomes 'granted' — which is what they are)
--   • NEW functions (service_role only): rc_event_begin, rc_event_finish, rc_apply_subscriber
-- Entitlement rules (which event types activate / deactivate Pro) are unchanged;
-- they still live in the webhook. No existing data is modified or deleted.
-- =============================================================================

create table if not exists public.rc_webhook_events (
  event_id     text primary key,
  app_user_id  text,
  type         text,
  product_id   text,
  event_at     timestamptz,
  status       text not null default 'processing'
               check (status in ('processing', 'done', 'ignored', 'failed')),
  attempts     integer not null default 1,
  result       jsonb,
  error        text,
  received_at  timestamptz not null default now(),
  processed_at timestamptz
);
create index if not exists rc_webhook_events_user_idx on public.rc_webhook_events (app_user_id, event_at desc);
alter table public.rc_webhook_events enable row level security;   -- service role only

-- {proceed:true} → process it. {proceed:false, duplicate:true} → already processed
-- (acknowledge 200). {proceed:false, in_progress:true} → a concurrent delivery is
-- processing it (return 409 so RevenueCat retries later). Failed events re-run.
create or replace function public.rc_event_begin(p_event_id text, p_user text, p_type text,
                                                 p_product text, p_event_at timestamptz)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r public.rc_webhook_events;
begin
  insert into public.rc_webhook_events (event_id, app_user_id, type, product_id, event_at)
    values (p_event_id, p_user, p_type, p_product, p_event_at)
    on conflict (event_id) do nothing;
  if found then return jsonb_build_object('proceed', true); end if;
  select * into r from public.rc_webhook_events where event_id = p_event_id for update;
  if r.status in ('done', 'ignored') then
    return jsonb_build_object('proceed', false, 'duplicate', true, 'status', r.status);
  end if;
  if r.status = 'processing' and r.received_at > now() - interval '2 minutes' then
    return jsonb_build_object('proceed', false, 'in_progress', true);
  end if;
  update public.rc_webhook_events
     set status = 'processing', attempts = attempts + 1, received_at = now(), error = null
   where event_id = p_event_id;
  return jsonb_build_object('proceed', true, 'retry', true);
end $$;

create or replace function public.rc_event_finish(p_event_id text, p_status text,
                                                  p_result jsonb default null, p_error text default null)
returns void language sql security definer set search_path = public as $$
  update public.rc_webhook_events
     set status = p_status, result = p_result, error = left(p_error, 1000), processed_at = now()
   where event_id = p_event_id;
$$;

alter table public.subscribers add column if not exists last_event_at timestamptz;

-- Apply one subscription event to public.subscribers, in event order:
--   • an event OLDER than the last applied one is ignored (stale delivery);
--   • a late EXPIRATION for an earlier period (its expiry is before the expiry we
--     already hold, which is still in the future) is ignored — it must not
--     downgrade a user who has since renewed.
-- Returns {applied:bool, reason?}.
create or replace function public.rc_apply_subscriber(p_user uuid, p_active boolean,
    p_expires_at timestamptz, p_event_at timestamptz, p_type text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.subscribers;
begin
  select * into s from public.subscribers where user_id = p_user for update;
  if found then
    if s.last_event_at is not null and p_event_at is not null and p_event_at < s.last_event_at then
      return jsonb_build_object('applied', false, 'reason', 'stale_event');
    end if;
    if p_type = 'EXPIRATION' and s.is_active and s.expires_at is not null and s.expires_at > now()
       and p_expires_at is not null and p_expires_at < s.expires_at - interval '1 minute' then
      return jsonb_build_object('applied', false, 'reason', 'superseded_by_renewal');
    end if;
  end if;
  insert into public.subscribers (user_id, entitlement, is_active, expires_at, rc_app_user_id, updated_at, last_event_at)
    values (p_user, 'pro', p_active, p_expires_at, p_user::text, now(), p_event_at)
  on conflict (user_id) do update
    set entitlement = 'pro', is_active = excluded.is_active, expires_at = excluded.expires_at,
        rc_app_user_id = excluded.rc_app_user_id, updated_at = now(),
        last_event_at = greatest(public.subscribers.last_event_at, excluded.last_event_at);
  return jsonb_build_object('applied', true);
end $$;

-- Referral reward: claim-before-grant (the edge function inserts a 'pending' row
-- BEFORE calling RevenueCat, so two concurrent requests can't both grant).
alter table public.referral_rewards add column if not exists status text not null default 'granted';
do $$ begin
  alter table public.referral_rewards add constraint referral_rewards_status_chk
    check (status in ('pending', 'granted'));
exception when duplicate_object then null; end $$;

revoke all on function public.rc_event_begin(text, text, text, text, timestamptz)              from public, anon, authenticated;
revoke all on function public.rc_event_finish(text, text, jsonb, text)                         from public, anon, authenticated;
revoke all on function public.rc_apply_subscriber(uuid, boolean, timestamptz, timestamptz, text) from public, anon, authenticated;
grant execute on function public.rc_event_begin(text, text, text, text, timestamptz)              to service_role;
grant execute on function public.rc_event_finish(text, text, jsonb, text)                         to service_role;
grant execute on function public.rc_apply_subscriber(uuid, boolean, timestamptz, timestamptz, text) to service_role;
revoke all on table public.rc_webhook_events from anon, authenticated;

-- ---- DOWN (manual) ------------------------------------------------------------
-- alter table public.referral_rewards drop constraint if exists referral_rewards_status_chk, drop column if exists status;
-- drop function if exists public.rc_apply_subscriber(uuid, boolean, timestamptz, timestamptz, text);
-- alter table public.subscribers drop column if exists last_event_at;
-- drop function if exists public.rc_event_finish(text, text, jsonb, text);
-- drop function if exists public.rc_event_begin(text, text, text, text, timestamptz);
-- drop table if exists public.rc_webhook_events;
