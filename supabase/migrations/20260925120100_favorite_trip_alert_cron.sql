-- Apply AFTER 20260925120000_favorite_trip_alerts.sql. Before replacing the worker,
-- copy the private singleton secret to Edge env TRIP_ALERT_CRON_SECRET using
-- an administrator session and secret management (never a tracked file).
-- Existing URL/JWT configuration remains unchanged.
DO $$
BEGIN
  IF EXISTS(SELECT 1 FROM cron.job WHERE jobname='notify-bus-approaching') THEN
    PERFORM cron.unschedule('notify-bus-approaching');
  END IF;
END;
$$;
SELECT cron.schedule('notify-bus-approaching','* * * * *',$cron$
  SELECT net.http_post(
    url := (SELECT value FROM public.cron_edge_function_config WHERE key='notify_bus_approaching_url'),
    headers := jsonb_build_object(
      'Content-Type','application/json',
      'Authorization','Bearer ' || (SELECT value FROM public.cron_edge_function_config WHERE key='notify_bus_approaching_key'),
      'x-trip-alert-secret',(SELECT invocation_secret FROM public.favorite_trip_alert_worker_config WHERE singleton)
    ),
    body := '{}'::jsonb,
    timeout_milliseconds := 120000
  );
$cron$);
