-- Roll back the portal first. Never alter existing campaigns or deliveries.
-- Keep the additive exact-audience matcher so queued v2 campaigns stay scoped.
BEGIN;
DROP FUNCTION IF EXISTS public.enqueue_manual_notification_campaign_v2(uuid,uuid,text,text,jsonb,text[]);
DROP FUNCTION IF EXISTS public.preview_manual_notification_audience_v2(jsonb,uuid,text[]);
DROP FUNCTION IF EXISTS public.normalize_manual_notification_audience_v2(jsonb,text[]);
COMMIT;
