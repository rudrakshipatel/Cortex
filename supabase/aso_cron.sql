-- ASO Intelligence — daily App Store position check (pg_cron → aso-check).
-- Run once in the Supabase SQL editor AFTER aso.sql and after deploying the
-- `aso-check` function. Safe to re-run (unschedules first).
--
-- Fires every 10 minutes from 02:00 to 05:50 UTC (24 calls). Each call checks
-- only keyword × country pairs that have no successful result for today, for
-- up to ~115 s at ~19 requests/minute, then stops; the next call resumes. Once
-- everything is collected the remaining calls return immediately WITHOUT
-- calling Apple. Capacity ≈ 24 × 35 ≈ 800 pairs per night (e.g. 160 keywords ×
-- 5 countries). Widen the hour range if you track more than that.
--
-- No secret appears here: the shared secret is read from Supabase Vault at run
-- time (created by aso.sql), and the function URL is public.

select cron.unschedule('aso-daily-check')
where exists (select 1 from cron.job where jobname = 'aso-daily-check');

select cron.schedule(
  'aso-daily-check',
  '*/10 2-5 * * *',
  $$
  select net.http_post(
    url     := 'https://lrzvmzkrtwawpiqxrkik.supabase.co/functions/v1/aso-check',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'x-aso-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'aso_cron_secret')
    ),
    body    := '{"trigger":"schedule"}'::jsonb,
    timeout_milliseconds := 20000
  );
  $$
);

-- Verify:        select jobname, schedule, active from cron.job where jobname = 'aso-daily-check';
-- Recent calls:  select * from cron.job_run_details where jobid = (select jobid from cron.job where jobname='aso-daily-check') order by start_time desc limit 10;
-- Run log:       select * from public.aso_runs order by started_at desc limit 20;
-- Remove:        select cron.unschedule('aso-daily-check');
