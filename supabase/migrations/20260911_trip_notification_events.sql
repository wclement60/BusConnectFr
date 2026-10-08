-- Deploy both RPC-aware notify-trip-delay and notify-trip-cancellation BEFORE
-- applying this migration. They use the legacy conflict target until this RPC
-- is available. Confirm no other deployed sender uses (user_id, trip_id).
-- This transaction switches inbox identity atomically; existing rows and read
-- states are preserved. No delivery receipt/outbox is introduced here.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

ALTER TABLE public.user_notifications
  ADD COLUMN IF NOT EXISTS event_key text,
  ADD COLUMN IF NOT EXISTS service_date date;

CREATE UNIQUE INDEX IF NOT EXISTS user_notifications_user_event_unique
  ON public.user_notifications (user_id, event_key);

-- The live legacy unique index may be owned by a UNIQUE constraint.
-- Drop its owner when present, otherwise drop only that verified index.
DO $$
DECLARE
  constraint_name text;
BEGIN
  SELECT c.conname INTO constraint_name
  FROM pg_constraint c
  WHERE c.conrelid = 'public.user_notifications'::regclass
    AND c.contype = 'u'
    AND c.conindid = to_regclass('public.user_notifications_user_trip_unique');
  IF constraint_name IS NOT NULL THEN
    EXECUTE format('ALTER TABLE public.user_notifications DROP CONSTRAINT %I', constraint_name);
  ELSE
    DROP INDEX IF EXISTS public.user_notifications_user_trip_unique;
  END IF;
END;
$$;

-- Legacy plain INSERT senders (notably overlapping bus-approaching cron runs)
-- still need their original guard. Event-aware rows bypass this partial index.
CREATE UNIQUE INDEX IF NOT EXISTS user_notifications_user_legacy_trip_unique
  ON public.user_notifications (user_id, trip_id)
  WHERE event_key IS NULL;

CREATE OR REPLACE FUNCTION public.store_trip_notification_event_v1(
  p_event_key text,
  p_service_date date,
  p_user_id uuid,
  p_title text,
  p_body text,
  p_type text,
  p_network_id text,
  p_route_id text,
  p_trip_id text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  notification_id uuid;
  was_created boolean;
  badge_count integer;
BEGIN
  IF p_type IS NULL OR p_type NOT IN ('trip_delay', 'trip_cancellation')
    OR p_event_key IS NULL
    OR p_event_key !~ ('^' || p_type || ':v1:[0-9a-f]{64}$')
    OR nullif(btrim(p_network_id), '') IS NULL
    OR nullif(btrim(p_trip_id), '') IS NULL THEN
    RAISE EXCEPTION 'Invalid trip notification event' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.user_notifications (
    user_id, title, body, type, network_id, route_id, trip_id,
    is_read, event_key, service_date
  ) VALUES (
    p_user_id, p_title, p_body, p_type, p_network_id, p_route_id, p_trip_id,
    false, p_event_key, p_service_date
  )
  ON CONFLICT (user_id, event_key) DO NOTHING
  RETURNING id INTO notification_id;

  was_created := FOUND;
  IF was_created THEN
    -- The event and its badge increment commit together, exactly once.
    badge_count := public.increment_user_badge(p_user_id);
  ELSE
    SELECT n.id INTO notification_id
      FROM public.user_notifications n
      WHERE n.user_id = p_user_id AND n.event_key = p_event_key;
    SELECT COALESCE((SELECT b.count FROM public.user_badge b WHERE b.user_id = p_user_id), 0)
      INTO badge_count;
  END IF;

  IF notification_id IS NULL THEN
    RAISE EXCEPTION 'Trip notification could not be persisted';
  END IF;
  RETURN jsonb_build_object('id', notification_id::text, 'created', was_created, 'badge', badge_count);
END;
$$;

REVOKE ALL ON FUNCTION public.store_trip_notification_event_v1(text, date, uuid, text, text, text, text, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.store_trip_notification_event_v1(text, date, uuid, text, text, text, text, text, text)
  TO service_role;

COMMENT ON COLUMN public.user_notifications.event_key IS
  'Deterministic source event identity for trip delay/cancellation; NULL preserves legacy notification rows.';
COMMENT ON COLUMN public.user_notifications.service_date IS
  'Service day of a trip notification, independent of the day the webhook was processed.';

NOTIFY pgrst, 'reload schema';
COMMIT;
