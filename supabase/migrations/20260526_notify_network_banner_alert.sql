-- Notifie les utilisateurs (réseau en favori) quand une alerte bandeau est publiée.
-- Prérequis : extension pg_net activée (Dashboard → Database → Extensions).

CREATE EXTENSION IF NOT EXISTS pg_net WITH SCHEMA extensions;

-- Colonne pour dédupliquer les notifications inbox par alerte bandeau
ALTER TABLE public.user_notifications
    ADD COLUMN IF NOT EXISTS banner_alert_id integer;

CREATE UNIQUE INDEX IF NOT EXISTS user_notifications_user_banner_alert_idx
    ON public.user_notifications (user_id, banner_alert_id)
    WHERE banner_alert_id IS NOT NULL;

INSERT INTO public.cron_edge_function_config (key, value) VALUES
    ('notify_network_banner_alert_url', 'https://feemilcayxlszizvedii.supabase.co/functions/v1/notify-network-banner-alert'),
    ('notify_network_banner_alert_key', '')
ON CONFLICT (key) DO UPDATE SET
    value = EXCLUDED.value,
    updated_at = now()
WHERE cron_edge_function_config.key = 'notify_network_banner_alert_url';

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
    -- Publication : INSERT actif ou réactivation (etat 0 → 1)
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
        headers := jsonb_build_object(
            'Content-Type', 'application/json',
            'Authorization', 'Bearer ' || v_key
        ),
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
        )
    );

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_notify_network_banner_alert ON public.alert_reseau;
CREATE TRIGGER trg_notify_network_banner_alert
    AFTER INSERT OR UPDATE OF etat ON public.alert_reseau
    FOR EACH ROW
    EXECUTE FUNCTION public.notify_network_banner_alert_edge();

COMMENT ON FUNCTION public.notify_network_banner_alert_edge() IS
'Appelle notify-network-banner-alert pour prévenir les utilisateurs ayant le réseau en favori.';
