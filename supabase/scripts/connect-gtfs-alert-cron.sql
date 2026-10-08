-- Run only after copying the private singleton invocation_secret to the Edge
-- secret TRIP_ALERT_CRON_SECRET. Do not print or commit its value.
-- Adds one header to the existing command; job ID, active state, schedule,
-- gateway authorization, endpoint, body and timeout are preserved verbatim.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='30s';
ALTER TABLE public.favorite_trip_alert_worker_config ADD COLUMN IF NOT EXISTS previous_cron_command text;
ALTER TABLE public.favorite_trip_alert_worker_config ADD COLUMN IF NOT EXISTS previous_cron_job_id bigint;
DO $migration$
DECLARE target bigint; matches integer; original text; updated text;
BEGIN
 SELECT count(*),min(jobid) INTO matches,target FROM cron.job
 WHERE jobname='notify-bus-approaching' OR command LIKE '%notify_bus_approaching_url%';
 IF matches<>1 THEN RAISE EXCEPTION 'Expected exactly one existing bus approaching cron'; END IF;
 SELECT command INTO original FROM cron.job WHERE jobid=target;
 IF original LIKE '%x-trip-alert-secret%' THEN
   IF original LIKE '%favorite_trip_alert_worker_config%' THEN RETURN; END IF;
   RAISE EXCEPTION 'Unexpected existing secret header';
 END IF;
 IF NOT EXISTS(SELECT 1 FROM public.favorite_trip_alert_worker_config WHERE singleton AND length(invocation_secret)>=32) THEN
   RAISE EXCEPTION 'Private worker secret missing';
 END IF;
 IF original NOT LIKE '%notify_bus_approaching_url%' OR original NOT LIKE '%notify_bus_approaching_key%'
 OR original !~ 'headers\s*:=\s*jsonb_build_object\(' THEN RAISE EXCEPTION 'Unexpected existing cron command'; END IF;
 UPDATE public.favorite_trip_alert_worker_config SET
   previous_cron_command=COALESCE(previous_cron_command,original),
   previous_cron_job_id=COALESCE(previous_cron_job_id,target)
 WHERE singleton AND (previous_cron_job_id IS NULL OR previous_cron_job_id=target);
 IF NOT FOUND THEN RAISE EXCEPTION 'Cron identity changed since previous rollout'; END IF;
 updated:=regexp_replace(original,'headers\s*:=\s*jsonb_build_object\(',
   $header$headers := jsonb_build_object('x-trip-alert-secret',(SELECT invocation_secret FROM public.favorite_trip_alert_worker_config WHERE singleton),$header$);
 PERFORM cron.alter_job(job_id:=target,command:=updated);
END;
$migration$;
COMMIT;
