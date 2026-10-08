-- Passer le poll info trafic de 1 min → 30 secondes
-- (les APIs n'ont pas de webhook ; délai max ~30 s)

DO $$
BEGIN
  PERFORM cron.unschedule('notify-line-disruptions');
EXCEPTION WHEN OTHERS THEN
  NULL;
END $$;

SELECT cron.schedule(
  'notify-line-disruptions',
  '30 seconds',
  $cron$
  SELECT net.http_post(
    url := (SELECT value FROM public.cron_edge_function_config
            WHERE key = 'notify_line_disruptions_url'),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer ' || (
        SELECT value FROM public.cron_edge_function_config
        WHERE key = 'notify_line_disruptions_key'
      )
    ),
    body := '{}'::jsonb,
    timeout_milliseconds := 120000
  );
  $cron$
);
