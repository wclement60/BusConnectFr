-- Correctifs notify-network-banner-alert :
-- 1. Contrainte UNIQUE requise par PostgREST pour l'upsert inbox
-- 2. Timeout pg_net augmenté (envoi massif > 5 s)

DROP INDEX IF EXISTS public.user_notifications_user_banner_alert_idx;

ALTER TABLE public.user_notifications
    DROP CONSTRAINT IF EXISTS user_notifications_user_banner_alert_unique;

ALTER TABLE public.user_notifications
    ADD CONSTRAINT user_notifications_user_banner_alert_unique
    UNIQUE (user_id, banner_alert_id);

CREATE OR REPLACE FUNCTION public.notify_network_banner_alert_edge()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_url text;
    v_key text;
    v_should_notify boolean := false;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_should_notify := COALESCE(NEW.etat, 0) = 1;
    ELSIF TG_OP = 'UPDATE' THEN
        v_should_notify := COALESCE(NEW.etat, 0) = 1
            AND COALESCE(OLD.etat, 0) IS DISTINCT FROM 1;
    END IF;

    IF NOT v_should_notify THEN
        RETURN NEW;
    END IF;

    SELECT value INTO v_url
    FROM public.cron_edge_function_config
    WHERE key = 'notify_network_banner_alert_url';

    SELECT value INTO v_key
    FROM public.cron_edge_function_config
    WHERE key = 'notify_network_banner_alert_key';

    v_url := COALESCE(
        v_url,
        'https://feemilcayxlszizvedii.supabase.co/functions/v1/notify-network-banner-alert'
    );

    IF v_key IS NULL OR v_key = '' THEN
        RAISE WARNING 'notify_network_banner_alert_key manquant dans cron_edge_function_config';
        RETURN NEW;
    END IF;

    PERFORM net.http_post(
        url := v_url,
        body := jsonb_build_object(
            'type', TG_OP,
            'table', 'alert_reseau',
            'schema', 'public',
            'record', jsonb_build_object(
                'id', NEW.id,
                'network_id', NEW.network_id,
                'nom', NEW.nom,
                'message', NEW.message,
                'etat', NEW.etat,
                'color', NEW.color,
                'created_at', NEW.created_at
            ),
            'old_record', CASE
                WHEN TG_OP = 'UPDATE' THEN jsonb_build_object(
                    'id', OLD.id,
                    'network_id', OLD.network_id,
                    'nom', OLD.nom,
                    'message', OLD.message,
                    'etat', OLD.etat,
                    'color', OLD.color,
                    'created_at', OLD.created_at
                )
                ELSE NULL
            END
        ),
        headers := jsonb_build_object(
            'Content-Type', 'application/json',
            'Authorization', 'Bearer ' || v_key
        ),
        timeout_milliseconds := 120000
    );

    RETURN NEW;
END;
$$;
