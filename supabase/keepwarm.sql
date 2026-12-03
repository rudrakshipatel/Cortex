-- Keep the simulator-voice edge function (isolate + Postgres connection) warm so
-- real voice turns don't pay ~0.5s cold-start setup latency. Pings every 2 minutes.
-- Run once in the Supabase SQL Editor. Safe to re-run (unschedules first).
--
-- The Authorization token below is the project's PUBLIC anon key (same one shipped
-- in the app) — it only gets the ping past the gateway; the ?ping=1 path does no
-- user work and returns immediately.

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- Remove any previous copy of the job, then (re)create it.
select cron.unschedule('sim-voice-keepwarm')
where exists (select 1 from cron.job where jobname = 'sim-voice-keepwarm');

select cron.schedule(
  'sim-voice-keepwarm',
  '*/2 * * * *',
  $$
  select net.http_post(
    url     := 'https://lrzvmzkrtwawpiqxrkik.supabase.co/functions/v1/simulator-voice?ping=1',
    headers := jsonb_build_object(
      'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImxyenZtemtydHdhd3BpcXhya2lrIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODE4ODI3MzYsImV4cCI6MjA5NzQ1ODczNn0.Wl1a9zNr2BfJSeZaL9pkic_wDy7clQNchfHHJ5D23tA',
      'Content-Type', 'application/json'
    ),
    body := '{}'::jsonb
  );
  $$
);

-- To verify:   select * from cron.job where jobname = 'sim-voice-keepwarm';
-- To remove:   select cron.unschedule('sim-voice-keepwarm');
