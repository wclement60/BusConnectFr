-- Target: feemilcayxlszizvedii. Restore saving per-trip settings only.
-- Full alert worker rollout remains separate; this does not enable any push.
-- Idempotent with the complete 20260925120000 migration.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';
ALTER TABLE public.favorite_trips
  ADD COLUMN IF NOT EXISTS alert_preferences jsonb;
NOTIFY pgrst, 'reload schema';
COMMIT;
