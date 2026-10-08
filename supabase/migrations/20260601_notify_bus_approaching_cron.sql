-- ============================================================================
-- Cron : notify-bus-approaching
--
-- Planifie l'appel de l'Edge Function `notify-bus-approaching` toutes les
-- minutes via pg_cron + pg_net. La fonction utilise sa propre clé service
-- (SB_SERVICE_KEY) en interne pour lire la base ; l'en-tête Authorization du
-- cron sert uniquement à passer la passerelle (clé anon suffit).
--
-- Idempotent : on déplanifie l'éventuel job existant avant de le recréer.
-- Prérequis : extensions pg_cron et pg_net activées
--   (Dashboard → Database → Extensions).
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA extensions;
CREATE EXTENSION IF NOT EXISTS pg_net  WITH SCHEMA extensions;

-- URL + clé d'invocation stockées dans la table de config partagée.
-- La clé est la clé ANON (publique, déjà utilisée par record-vehicle-positions) :
-- elle sert juste à passer la passerelle. La fonction utilise SB_SERVICE_KEY en
-- interne pour accéder à la base.
INSERT INTO public.cron_edge_function_config (key, value) VALUES
  ('notify_bus_approaching_url', 'https://feemilcayxlszizvedii.supabase.co/functions/v1/notify-bus-approaching'),
  ('notify_bus_approaching_key', 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImZlZW1pbGNheXhsc3ppenZlZGlpIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NDUxNDkwNzcsImV4cCI6MjA2MDcyNTA3N30.vJ7r2kI7ba_wMqsGNhJ5PNI5O5RL3cBY7hDh8uqHF2A')
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now();

-- Déplanifie l'ancien job s'il existe (évite les doublons).
DO $$
BEGIN
  PERFORM cron.unschedule('notify-bus-approaching');
EXCEPTION WHEN OTHERS THEN
  NULL;
END $$;

-- Replanifie toutes les minutes.
SELECT cron.schedule(
  'notify-bus-approaching',
  '* * * * *',
  $cron$
  SELECT net.http_post(
    url := (SELECT value FROM public.cron_edge_function_config
            WHERE key = 'notify_bus_approaching_url'),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer ' || (
        SELECT value FROM public.cron_edge_function_config
        WHERE key = 'notify_bus_approaching_key'
      )
    ),
    body := '{}'::jsonb,
    -- La fonction interroge tous les flux GTFS-RT temps réel et traite TOUS les
    -- favoris (1900+). pg_net coupe la connexion à 5s par défaut, ce qui tuait
    -- l'exécution avant l'envoi des push. On laisse une marge confortable.
    timeout_milliseconds := 120000
  );
  $cron$
);
