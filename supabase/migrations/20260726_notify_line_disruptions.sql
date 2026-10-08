-- ============================================================================
-- Info trafic lignes favorites (Oise Mob + Amétis)
--
-- - Table de dédoublonnage des perturbations déjà vues
-- - Colonne inbox pour upsert unique
-- - Cron pg_net → Edge Function notify-line-disruptions (toutes les 30 s ; voir migration _30s)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.seen_traffic_disruptions (
    id              bigserial PRIMARY KEY,
    source          text        NOT NULL,
    external_id     text        NOT NULL,
    network_id      text,
    title           text,
    line_numbers    text[]      NOT NULL DEFAULT '{}',
    first_seen_at   timestamptz NOT NULL DEFAULT now(),
    notified_at     timestamptz,
    CONSTRAINT seen_traffic_disruptions_source_external_unique
        UNIQUE (source, external_id)
);

CREATE INDEX IF NOT EXISTS seen_traffic_disruptions_source_seen_idx
    ON public.seen_traffic_disruptions (source, first_seen_at DESC);

ALTER TABLE public.seen_traffic_disruptions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Service role manages seen_traffic_disruptions"
    ON public.seen_traffic_disruptions;
CREATE POLICY "Service role manages seen_traffic_disruptions"
    ON public.seen_traffic_disruptions
    FOR ALL
    USING (auth.role() = 'service_role')
    WITH CHECK (auth.role() = 'service_role');

COMMENT ON TABLE public.seen_traffic_disruptions IS
    'Perturbations Oise Mob / Instant System (Amétis) déjà observées par le poller push.';

-- Inbox : clé de dédoublonnage par perturbation externe
-- (PostgreSQL autorise plusieurs NULL dans une UNIQUE → OK pour les autres types)
ALTER TABLE public.user_notifications
    ADD COLUMN IF NOT EXISTS external_disruption_id text;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'user_notifications_user_disruption_unique'
  ) THEN
    ALTER TABLE public.user_notifications
      ADD CONSTRAINT user_notifications_user_disruption_unique
      UNIQUE (user_id, external_disruption_id);
  END IF;
END $$;

-- Config cron (même projet / clé anon que les autres jobs)
INSERT INTO public.cron_edge_function_config (key, value) VALUES
  ('notify_line_disruptions_url', 'https://feemilcayxlszizvedii.supabase.co/functions/v1/notify-line-disruptions'),
  ('notify_line_disruptions_key', 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImZlZW1pbGNheXhsc3ppenZlZGlpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NDUxNDkwNzcsImV4cCI6MjA2MDcyNTA3N30.vJ7r2kI7ba_wMqsGNhJ5PNI5O5RL3cBY7hDh8uqHF2A')
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now();

CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pg_net  WITH SCHEMA extensions;

DO $$
BEGIN
  PERFORM cron.unschedule('notify-line-disruptions');
EXCEPTION WHEN OTHERS THEN
  NULL;
END $$;

-- Toutes les minutes (quasi temps réel — les APIs n'ont pas de webhook)
SELECT cron.schedule(
  'notify-line-disruptions',
  '* * * * *',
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
