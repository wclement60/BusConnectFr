-- Run after deploying the IDFM worker gate. No secret is printed or placed in
-- the stored cron command. Preserve its job ID, cadence, active state, gateway
-- authorization, endpoint, body and timeout; add only the private IDFM header.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';
DO $migration$
DECLARE target bigint; matches integer; original text; updated text;
    addition text := $header$headers := jsonb_build_object('x-idfm-traffic-secret',(SELECT invocation_secret FROM public.idfm_traffic_notification_config WHERE singleton),$header$;
BEGIN
    SELECT count(*),min(jobid) INTO matches,target FROM cron.job
    WHERE jobname='notify-line-disruptions' OR command LIKE '%notify_line_disruptions_url%';
    IF matches <> 1 THEN RAISE EXCEPTION 'Expected exactly one existing line disruption cron'; END IF;
    SELECT command INTO original FROM cron.job WHERE jobid=target;
    IF original LIKE '%x-idfm-traffic-secret%' THEN
        IF pg_catalog.strpos(original, addition) > 0
           AND EXISTS(SELECT 1 FROM public.idfm_traffic_notification_config
               WHERE singleton AND previous_cron_job_id=target AND previous_cron_command IS NOT NULL) THEN
            RETURN;
        END IF;
        RAISE EXCEPTION 'Unexpected existing IDFM secret header';
    END IF;
    IF NOT EXISTS(SELECT 1 FROM public.idfm_traffic_notification_config
                  WHERE singleton AND invocation_secret ~ '^[0-9a-f]{64}$') THEN
        RAISE EXCEPTION 'Private IDFM worker configuration missing';
    END IF;
    IF original NOT LIKE '%notify_line_disruptions_url%'
       OR original NOT LIKE '%notify_line_disruptions_key%'
       OR original !~ 'headers\s*:=\s*jsonb_build_object\(' THEN
        RAISE EXCEPTION 'Unexpected existing line disruption cron command';
    END IF;
    UPDATE public.idfm_traffic_notification_config SET
        previous_cron_command=COALESCE(previous_cron_command, original),
        previous_cron_job_id=COALESCE(previous_cron_job_id, target)
    WHERE singleton AND (previous_cron_job_id IS NULL OR previous_cron_job_id=target);
    IF NOT FOUND THEN RAISE EXCEPTION 'Cron identity changed since previous IDFM rollout'; END IF;
    updated := pg_catalog.regexp_replace(original, 'headers\s*:=\s*jsonb_build_object\(', addition);
    PERFORM cron.alter_job(job_id:=target, command:=updated);
END;
$migration$;
COMMIT;
