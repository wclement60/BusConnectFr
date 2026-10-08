-- Restore the previous worker first. Keeps job ID, schedule and enabled state.
-- The original command remains private; never select it into deployment logs.
BEGIN;
DO $rollback$
DECLARE previous text; target bigint;
BEGIN
 SELECT previous_cron_command,previous_cron_job_id INTO previous,target
 FROM public.favorite_trip_alert_worker_config WHERE singleton;
 IF previous IS NULL OR target IS NULL THEN RAISE EXCEPTION 'No saved cron command'; END IF;
 IF NOT EXISTS(SELECT 1 FROM cron.job WHERE jobid=target AND jobname='notify-bus-approaching') THEN RAISE EXCEPTION 'Cron identity changed'; END IF;
 PERFORM cron.alter_job(job_id:=target,command:=previous);
END;
$rollback$;
COMMIT;
