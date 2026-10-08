-- Resolving a freshly published Cityway journey can take up to 20 seconds,
-- followed by inbox persistence and APNs/FCM delivery. Preserve the existing
-- webhook endpoint, authentication, body, events and enabled state verbatim.
BEGIN;
SET LOCAL lock_timeout = '5s';

DO $migration$
DECLARE
  original_definition text;
  updated_definition text;
  original_enabled "char";
  original_timeout text;
  trigger_oid oid;
BEGIN
  SELECT t.oid, pg_get_triggerdef(t.oid), t.tgenabled
    INTO trigger_oid, original_definition, original_enabled
    FROM pg_trigger t
    JOIN pg_proc p ON p.oid = t.tgfoid
    JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE t.tgrelid = 'public.delayed_trips'::regclass
     AND t.tgname = 'notify-trip-delay'
     AND NOT t.tgisinternal
     AND t.tgnargs = 5
     AND n.nspname = 'supabase_functions'
     AND p.proname = 'http_request';
  IF trigger_oid IS NULL THEN
    RAISE EXCEPTION 'Expected delayed_trips HTTP webhook was not found';
  END IF;

  original_timeout := substring(original_definition FROM $pattern$, '([0-9]+)'\)$$pattern$);
  IF original_timeout IS NULL THEN
    RAISE EXCEPTION 'Unexpected delayed_trips webhook timeout argument';
  END IF;
  IF original_timeout::bigint >= 60000 THEN
    RETURN;
  END IF;
  IF original_timeout <> '5000' THEN
    RAISE EXCEPTION 'Webhook timeout changed since the incident review';
  END IF;
  updated_definition := regexp_replace(
    original_definition, $pattern$, '[0-9]+'\)$$pattern$, $replacement$, '60000')$replacement$
  );

  DROP TRIGGER "notify-trip-delay" ON public.delayed_trips;
  EXECUTE updated_definition;
  IF original_enabled = 'D' THEN
    ALTER TABLE public.delayed_trips DISABLE TRIGGER "notify-trip-delay";
  ELSIF original_enabled = 'R' THEN
    ALTER TABLE public.delayed_trips ENABLE REPLICA TRIGGER "notify-trip-delay";
  ELSIF original_enabled = 'A' THEN
    ALTER TABLE public.delayed_trips ENABLE ALWAYS TRIGGER "notify-trip-delay";
  END IF;

  -- Compare PostgreSQL's canonical definitions while ignoring only the timeout.
  -- Any unexpected change rolls the transaction back without exposing secrets.
  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
     WHERE t.tgrelid = 'public.delayed_trips'::regclass
       AND t.tgname = 'notify-trip-delay'
       AND t.tgenabled = original_enabled
       AND pg_get_triggerdef(t.oid) = updated_definition
  ) THEN
    RAISE EXCEPTION 'Webhook configuration did not survive timeout update';
  END IF;
END;
$migration$;

COMMIT;
