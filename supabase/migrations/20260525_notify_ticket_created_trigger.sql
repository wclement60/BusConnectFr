-- Déclenche notify-ticket-update à chaque nouveau ticket support (sans webhook manuel).
-- Prérequis : extension pg_net activée (Dashboard → Database → Extensions).

CREATE EXTENSION IF NOT EXISTS pg_net WITH SCHEMA extensions;

CREATE TABLE IF NOT EXISTS public.cron_edge_function_config (
    key text PRIMARY KEY,
    value text NOT NULL,
    updated_at timestamptz DEFAULT now()
);

ALTER TABLE public.cron_edge_function_config ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Service role can read cron config" ON public.cron_edge_function_config;
CREATE POLICY "Service role can read cron config"
ON public.cron_edge_function_config FOR SELECT
TO service_role
USING (true);

DROP POLICY IF EXISTS "Service role can manage cron config" ON public.cron_edge_function_config;
CREATE POLICY "Service role can manage cron config"
ON public.cron_edge_function_config FOR ALL
TO service_role
USING (true)
WITH CHECK (true);

INSERT INTO public.cron_edge_function_config (key, value) VALUES
    ('notify_ticket_update_url', 'https://feemilcayxlszizvedii.supabase.co/functions/v1/notify-ticket-update'),
    ('notify_ticket_update_key', '')
ON CONFLICT (key) DO UPDATE SET
    value = EXCLUDED.value,
    updated_at = now()
WHERE cron_edge_function_config.key = 'notify_ticket_update_url';

CREATE OR REPLACE FUNCTION public.notify_ticket_created_edge()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_url text;
    v_key text;
BEGIN
    SELECT value INTO v_url
    FROM public.cron_edge_function_config
    WHERE key = 'notify_ticket_update_url';

    SELECT value INTO v_key
    FROM public.cron_edge_function_config
    WHERE key = 'notify_ticket_update_key';

    v_url := COALESCE(
        v_url,
        'https://feemilcayxlszizvedii.supabase.co/functions/v1/notify-ticket-update'
    );

    IF v_key IS NULL OR v_key = '' THEN
        RAISE WARNING 'notify_ticket_update_key manquant dans cron_edge_function_config';
        RETURN NEW;
    END IF;

    PERFORM net.http_post(
        url := v_url,
        headers := jsonb_build_object(
            'Content-Type', 'application/json',
            'Authorization', 'Bearer ' || v_key
        ),
        body := jsonb_build_object(
            'type', 'INSERT',
            'table', 'support_tickets',
            'schema', 'public',
            'record', jsonb_build_object(
                'id', NEW.id,
                'ticket_number', NEW.ticket_number,
                'user_id', NEW.user_id,
                'subject', NEW.subject,
                'category', NEW.category,
                'priority', NEW.priority,
                'status', NEW.status,
                'initial_message', NEW.initial_message,
                'network_id', NEW.network_id,
                'route_id', NEW.route_id,
                'created_at', NEW.created_at
            )
        )
    );

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_notify_ticket_created ON public.support_tickets;
CREATE TRIGGER trg_notify_ticket_created
    AFTER INSERT ON public.support_tickets
    FOR EACH ROW
    EXECUTE FUNCTION public.notify_ticket_created_edge();

COMMENT ON FUNCTION public.notify_ticket_created_edge() IS
'Appelle l''Edge Function notify-ticket-update pour prévenir les admins à la création d''un ticket.';
