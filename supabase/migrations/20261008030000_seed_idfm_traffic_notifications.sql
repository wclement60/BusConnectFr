-- Initialize IDFM traffic observation atomically. This migration does not seed
-- production data, create inbox entries, send pushes, or modify cron schedules.
-- The trusted worker must supply one complete fresh feed after catalogue validation.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

-- The Edge worker checks the private cron header through a service-only RPC.
-- The secret itself is never returned by an RPC or embedded in the cron command.
CREATE TABLE IF NOT EXISTS public.idfm_traffic_notification_config (
    singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    invocation_secret text NOT NULL DEFAULT pg_catalog.replace(
        pg_catalog.gen_random_uuid()::text || pg_catalog.gen_random_uuid()::text, '-', ''
    ) CHECK (invocation_secret ~ '^[0-9a-f]{64}$'),
    previous_cron_command text,
    previous_cron_job_id bigint
);
ALTER TABLE public.idfm_traffic_notification_config ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.idfm_traffic_notification_config FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.idfm_traffic_notification_config TO service_role;
DROP POLICY IF EXISTS idfm_traffic_config_service_read ON public.idfm_traffic_notification_config;
CREATE POLICY idfm_traffic_config_service_read ON public.idfm_traffic_notification_config
    FOR SELECT TO service_role USING (true);
INSERT INTO public.idfm_traffic_notification_config(singleton) VALUES (true)
ON CONFLICT (singleton) DO NOTHING;

CREATE OR REPLACE FUNCTION public.idfm_traffic_invocation_allowed(p_secret text)
RETURNS boolean LANGUAGE sql STABLE SECURITY INVOKER SET search_path TO '' AS $function$
    SELECT p_secret IS NOT NULL AND p_secret ~ '^[0-9a-f]{64}$' AND EXISTS (
        SELECT 1 FROM public.idfm_traffic_notification_config
        WHERE singleton AND invocation_secret = p_secret
    );
$function$;
REVOKE ALL ON FUNCTION public.idfm_traffic_invocation_allowed(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.idfm_traffic_invocation_allowed(text) TO service_role;

CREATE OR REPLACE FUNCTION public.seed_idfm_traffic_notifications(p_alerts jsonb)
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $function$
DECLARE
    item jsonb;
    line jsonb;
BEGIN
    IF p_alerts IS NULL OR pg_catalog.jsonb_typeof(p_alerts) <> 'array' THEN
        RAISE EXCEPTION 'Invalid IDFM traffic seed' USING errcode = '22023';
    END IF;
    IF pg_catalog.jsonb_array_length(p_alerts) > 10000
       OR pg_catalog.octet_length(p_alerts::text) > 4194304 THEN
        RAISE EXCEPTION 'IDFM traffic seed exceeds bounds' USING errcode = '22023';
    END IF;

    -- Validate every item before touching any row, also on subsequent calls.
    FOR item IN SELECT value FROM pg_catalog.jsonb_array_elements(p_alerts) LOOP
        IF pg_catalog.jsonb_typeof(item) <> 'object' THEN
            RAISE EXCEPTION 'Invalid IDFM traffic seed item' USING errcode = '22023';
        END IF;
        IF (item - 'external_id' - 'title' - 'line_numbers') <> '{}'::jsonb
           OR pg_catalog.jsonb_typeof(item->'external_id') IS DISTINCT FROM 'string'
           OR pg_catalog.octet_length(item->>'external_id') NOT BETWEEN 1 AND 2048
           OR pg_catalog.btrim(item->>'external_id') = ''
           OR (item->>'external_id') ~ '[[:cntrl:]]'
           OR pg_catalog.jsonb_typeof(item->'title') IS DISTINCT FROM 'string'
           OR pg_catalog.char_length(item->>'title') > 16000
           OR pg_catalog.jsonb_typeof(item->'line_numbers') IS DISTINCT FROM 'array' THEN
            RAISE EXCEPTION 'Invalid IDFM traffic seed item' USING errcode = '22023';
        END IF;
        IF pg_catalog.jsonb_array_length(item->'line_numbers') > 10000 THEN
            RAISE EXCEPTION 'IDFM traffic seed lines exceed bounds' USING errcode = '22023';
        END IF;
        FOR line IN SELECT value FROM pg_catalog.jsonb_array_elements(item->'line_numbers') LOOP
            IF pg_catalog.jsonb_typeof(line) <> 'string'
               OR pg_catalog.char_length(line #>> '{}') NOT BETWEEN 1 AND 200
               OR pg_catalog.btrim(line #>> '{}') = ''
               OR (line #>> '{}') ~ '[[:cntrl:]]' THEN
                RAISE EXCEPTION 'Invalid IDFM traffic seed line' USING errcode = '22023';
            END IF;
        END LOOP;
    END LOOP;
    IF (SELECT count(DISTINCT value->>'external_id') FROM pg_catalog.jsonb_array_elements(p_alerts))
        <> pg_catalog.jsonb_array_length(p_alerts) THEN
        RAISE EXCEPTION 'Duplicate IDFM traffic seed identity' USING errcode = '22023';
    END IF;

    -- Different workers serialize initialization in the same transaction as the
    -- seed and marker. A partial/failed seed never makes another run send history.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('busconnect:traffic-notifications:idfm:seed:v1', 0)
    );
    IF EXISTS (SELECT 1 FROM public.seen_traffic_disruptions
               WHERE source = 'idfm_seed' AND external_id = 'v1') THEN
        RETURN true;
    END IF;

    INSERT INTO public.seen_traffic_disruptions
        (source, external_id, network_id, title, line_numbers, notified_at)
    SELECT 'idfm', value->>'external_id', 'IDFM', value->>'title',
        ARRAY(SELECT pg_catalog.jsonb_array_elements_text(value->'line_numbers')), NULL
    FROM pg_catalog.jsonb_array_elements(p_alerts)
    ON CONFLICT (source, external_id) DO NOTHING;

    -- An empty but validated snapshot is also an initialized source. The marker
    -- namespace cannot collide with an upstream alert ID and is never a push.
    INSERT INTO public.seen_traffic_disruptions
        (source, external_id, network_id, title, line_numbers, notified_at)
    VALUES ('idfm_seed', 'v1', 'IDFM', 'IDFM initial snapshot recorded', '{}'::text[], NULL);
    RETURN false;
END;
$function$;

REVOKE ALL ON FUNCTION public.seed_idfm_traffic_notifications(jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.seed_idfm_traffic_notifications(jsonb) TO service_role;
COMMENT ON FUNCTION public.seed_idfm_traffic_notifications(jsonb) IS
    'Service-only atomic IDFM initial observation. False: seed just committed without notifications; true: already initialized. Input: complete fresh snapshot [{external_id,title,line_numbers}].';
COMMIT;
