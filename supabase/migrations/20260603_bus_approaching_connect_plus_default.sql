-- Bus en approche : réservé CONNECT+, désactivé par défaut (opt-in).

ALTER TABLE user_preferences
  ALTER COLUMN notify_bus_approaching SET DEFAULT false;

UPDATE user_preferences
SET notify_bus_approaching = false
WHERE notify_bus_approaching = true;

COMMENT ON COLUMN user_preferences.notify_bus_approaching IS
  'Bus en approche de l''arrêt de départ favori (CONNECT+, opt-in)';
