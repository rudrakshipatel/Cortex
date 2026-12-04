-- =============================================================================
-- Curion — Credits ×10 rescale (decided 2026-12-04). NOT APPLIED YET.
--
-- 1 credit was $0.10 (Pro: 100/month; packs 50/100/200). It becomes $0.01
-- (Pro: 1,000/month; packs 500/1,000/2,000) for finer-grained charging.
--
-- To roll out (only when the app update ships):
--   1. apply supabase/credits.sql   (functions now grant 1,000 and charge per $0.01)
--   2. apply THIS file              (scales any existing balances ×10, once)
--   3. deploy revenuecat-webhook    (new pack product ids)
-- =============================================================================

do $$
begin
  if exists (select 1 from public.app_flags where key = 'credits_x10_done') then
    raise notice 'credits ×10 already applied'; return;
  end if;
  update public.credit_accounts
     set free_credits = free_credits * 10, paid_credits = paid_credits * 10, updated_at = now();
  insert into public.app_flags(key, enabled) values ('credits_x10_done', true);
end $$;
