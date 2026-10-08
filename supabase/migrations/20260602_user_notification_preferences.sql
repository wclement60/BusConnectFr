-- Préférences granulaires de notifications push / locales (opt-out, activées par défaut).

ALTER TABLE user_preferences
  ADD COLUMN IF NOT EXISTS notify_trip_cancelled boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS notify_trip_delay boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS notify_bus_approaching boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS notify_network_alerts boolean NOT NULL DEFAULT true;

COMMENT ON COLUMN user_preferences.notify_trip_cancelled IS 'Bus supprimé sur une ligne favorite';
COMMENT ON COLUMN user_preferences.notify_trip_delay IS 'Bus en retard sur une ligne favorite';
COMMENT ON COLUMN user_preferences.notify_bus_approaching IS 'Bus en approche de l''arrêt de départ favori';
COMMENT ON COLUMN user_preferences.notify_network_alerts IS 'Alertes bannière sur les réseaux favoris';
