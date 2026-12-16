-- Daily maintenance: missed-day warnings, close finished groups, pay invites, fill the queue.
-- Enable the pg_cron extension in the Supabase dashboard before applying this file.
-- If the extension is missing, this file records a notice and does not fail the rest of the schema.

do $cron$
begin
  begin
    create extension if not exists pg_cron;
  exception
    when others then
      raise notice 'pg_cron is not available yet (%). Enable it, then run this file again.', sqlerrm;
      return;
  end;

  if not exists (select 1 from pg_namespace where nspname = 'cron') then
    raise notice 'pg_cron did not create the cron schema. Enable the extension, then run this file again.';
    return;
  end if;

  if exists (select 1 from cron.job where jobname = 'groups-daily-maintenance') then
    perform cron.unschedule('groups-daily-maintenance');
  end if;

  perform cron.schedule(
    'groups-daily-maintenance',
    '15 0 * * *',
    $job$select public.run_daily_maintenance()$job$
  );
end
$cron$;
