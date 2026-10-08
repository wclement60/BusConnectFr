-- Redeploy the previous Edge Functions BEFORE this rollback.
-- No user data or GTFS rows are removed. Old v1 RPCs were never replaced.
BEGIN;
SET LOCAL lock_timeout = '5s';
DROP FUNCTION IF EXISTS public.favorite_trip_alert_candidates_legacy_v2(text[],timestamptz,integer,integer);
DROP FUNCTION IF EXISTS public.favorite_trip_external_subscriptions_v1(text[],timestamptz,integer,integer);
DROP FUNCTION IF EXISTS public.favorite_trip_external_recipients_v1(text,text,date,text);
NOTIFY pgrst,'reload schema';
COMMIT;
