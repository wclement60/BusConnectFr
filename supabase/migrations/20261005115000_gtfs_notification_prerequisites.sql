-- Production preflight 2026-10-05 confirmed that only the preference-column
-- hotfix and event-key inbox migration had been deployed. Install the missing
-- favorite-alert foundation before 20261005120000_gtfs_notification_sources.sql.
-- No cron job or Edge environment is changed; no notification is sent here.
-- Existing preferences are preserved; NOT VALID enforces new writes while
-- avoiding a failure or rewrite of an older saved preference payload.
-- Additive rollout. Apply after 20260911_trip_notification_events.sql, then
-- deploy the three Edge Functions in this delivery. Does not enable any user.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

ALTER TABLE public.favorite_trips ADD COLUMN IF NOT EXISTS alert_preferences jsonb;

CREATE OR REPLACE FUNCTION public.valid_favorite_trip_alert_preferences(p jsonb)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path = public, pg_temp AS $$
DECLARE item jsonb; field text;
BEGIN
  IF p IS NULL THEN RETURN true; END IF;
  IF jsonb_typeof(p) <> 'object' THEN RETURN false; END IF;
  IF p ? 'weekdays' THEN
    IF jsonb_typeof(p->'weekdays') <> 'array' THEN RETURN false; END IF;
    IF jsonb_array_length(p->'weekdays') > 7 THEN RETURN false; END IF;
    FOR item IN SELECT value FROM jsonb_array_elements(p->'weekdays') LOOP
      IF jsonb_typeof(item) <> 'number' OR item::text !~ '^[1-7]$' THEN RETURN false; END IF;
    END LOOP;
  END IF;
  FOREACH field IN ARRAY ARRAY['approaching','live_started','delay','cancellation'] LOOP
    IF p ? field AND jsonb_typeof(p->field) <> 'boolean' THEN RETURN false; END IF;
  END LOOP;
  FOREACH field IN ARRAY ARRAY['lead_minutes','stops_before'] LOOP
    IF p ? field THEN
      IF jsonb_typeof(p->field) <> 'number' OR p->>field !~ '^[0-9]{1,2}$' THEN RETURN false; END IF;
      IF (p->>field)::int < 1 OR (p->>field)::int > (CASE field WHEN 'lead_minutes' THEN 30 ELSE 5 END) THEN RETURN false; END IF;
    END IF;
  END LOOP;
  RETURN true;
END;
$$;
ALTER TABLE public.favorite_trips DROP CONSTRAINT IF EXISTS favorite_trip_alert_preferences_valid;
ALTER TABLE public.favorite_trips ADD CONSTRAINT favorite_trip_alert_preferences_valid
  CHECK (public.valid_favorite_trip_alert_preferences(alert_preferences)) NOT VALID;
COMMENT ON COLUMN public.favorite_trips.alert_preferences IS
  'Nullable legacy-compatible per-trip alerts. weekdays ISO Mon=1..Sun=7 ([]=paused); approaching/live_started/delay/cancellation; lead_minutes 1..30; stops_before 1..5. Global opt-outs still apply.';

-- Separate private singleton: NEVER put the invocation secret alongside public
-- anon keys in cron_edge_function_config. Generate only inside the database.
CREATE TABLE IF NOT EXISTS public.favorite_trip_alert_worker_config (
  singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
  invocation_secret text NOT NULL DEFAULT (gen_random_uuid()::text || gen_random_uuid()::text)
);
ALTER TABLE public.favorite_trip_alert_worker_config ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.favorite_trip_alert_worker_config FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.favorite_trip_alert_worker_config TO service_role;
INSERT INTO public.favorite_trip_alert_worker_config(singleton) VALUES(true) ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION public.favorite_trip_service_runs_v1(p_network text, p_trip text, p_day date)
RETURNS boolean LANGUAGE sql STABLE SET search_path = public, pg_temp AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.trips t WHERE t.network_id=p_network AND t.trip_id=p_trip
    AND NOT EXISTS (SELECT 1 FROM public.calendar_dates d WHERE d.network_id=t.network_id
      AND d.service_id=t.service_id AND d.date=p_day AND d.exception_type=2)
    AND (EXISTS (SELECT 1 FROM public.calendar_dates d WHERE d.network_id=t.network_id
      AND d.service_id=t.service_id AND d.date=p_day AND d.exception_type=1)
      OR EXISTS (SELECT 1 FROM public.calendar c WHERE c.network_id=t.network_id AND c.service_id=t.service_id
        AND p_day BETWEEN c.start_date AND c.end_date AND CASE extract(isodow FROM p_day)::int
        WHEN 1 THEN c.monday WHEN 2 THEN c.tuesday WHEN 3 THEN c.wednesday WHEN 4 THEN c.thursday
        WHEN 5 THEN c.friday WHEN 6 THEN c.saturday ELSE c.sunday END))
  );
$$;

-- Event rows are written only at a notification threshold, never for GPS ticks.
CREATE TABLE IF NOT EXISTS public.favorite_trip_alert_delivery (
  user_id uuid NOT NULL,
  event_key text NOT NULL,
  network_id text NOT NULL,
  trip_id text NOT NULL,
  departure_stop_id text NOT NULL,
  service_date date NOT NULL,
  kind text NOT NULL CHECK (kind IN ('bus_approaching','trip_live_started')),
  notification_id uuid,
  delivered boolean NOT NULL DEFAULT false,
  lease_token uuid,
  lease_until timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id,event_key)
);
CREATE INDEX IF NOT EXISTS favorite_trip_alert_delivery_lookup ON public.favorite_trip_alert_delivery
  (user_id,network_id,trip_id,departure_stop_id,service_date,kind) WHERE delivered;
CREATE INDEX IF NOT EXISTS favorite_trip_alert_delivery_retention ON public.favorite_trip_alert_delivery(service_date);
ALTER TABLE public.favorite_trip_alert_delivery ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.favorite_trip_alert_delivery FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.favorite_trip_alert_delivery TO service_role;

-- Filter users/days/service/window in PostgreSQL before fetching ANY live feed.
-- Europe/Paris matches the app's bus service-day policy; >24h GTFS departures
-- are evaluated on yesterday's service day after midnight.
CREATE OR REPLACE FUNCTION public.favorite_trip_alert_candidates_v1(
  p_now timestamptz DEFAULT now(), p_offset integer DEFAULT 0, p_limit integer DEFAULT 500
) RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
  WITH candidates AS (
    SELECT f.*, d.service_date, st.stop_sequence AS departure_sequence,
      ((d.service_date::timestamp + st.departure_time::interval) AT TIME ZONE 'Europe/Paris') AS scheduled_departure_at
    FROM public.favorite_trips f
    JOIN public.user_preferences p ON p.user_id=f.user_id AND p.notify_bus_approaching=true
    JOIN public.users u ON u.id=f.user_id AND u.connect_plus_expires_at>p_now
    CROSS JOIN LATERAL (VALUES ((p_now AT TIME ZONE 'Europe/Paris')::date),
      ((p_now AT TIME ZONE 'Europe/Paris')::date - 1)) AS d(service_date)
    JOIN LATERAL (
      SELECT min(s.stop_sequence) AS stop_sequence, min(s.departure_time) AS departure_time FROM public.stop_times s
      WHERE s.network_id=f.network_id AND s.trip_id=f.trip_id AND s.stop_id=f.departure_stop_id
      AND s.departure_time::text ~ '^[0-9]{1,2}:[0-5][0-9](:[0-5][0-9])?$'
      AND ((SELECT count(*) FROM public.stop_times duplicate WHERE duplicate.network_id=s.network_id
        AND duplicate.trip_id=s.trip_id AND duplicate.stop_id=s.stop_id)=1
        OR CASE WHEN f.scheduled_departure_time ~ '^[0-9]{1,2}:[0-5][0-9](:[0-5][0-9])?$' THEN
          split_part(s.departure_time::text,':',1)::int=split_part(f.scheduled_departure_time,':',1)::int
          AND split_part(s.departure_time::text,':',2)::int=split_part(f.scheduled_departure_time,':',2)::int ELSE false END)
      HAVING count(*)=1
    ) st ON true
    WHERE (COALESCE((f.alert_preferences->>'approaching')::boolean,true)
      OR COALESCE((f.alert_preferences->>'live_started')::boolean,false))
      AND (f.alert_preferences->'weekdays' IS NULL OR
        (f.alert_preferences->'weekdays') @> to_jsonb(ARRAY[extract(isodow FROM d.service_date)::int]))
      AND public.favorite_trip_service_runs_v1(f.network_id,f.trip_id,d.service_date)
      AND NOT EXISTS (SELECT 1 FROM public.cancelled_trips c WHERE c.network_id=f.network_id
        AND c.trip_id=f.trip_id AND c.cancellation_date=d.service_date)
  ), eligible AS (
    SELECT c.*, EXISTS (SELECT 1 FROM public.favorite_trip_alert_delivery e WHERE e.user_id=c.user_id
      AND e.network_id=c.network_id AND e.trip_id=c.trip_id AND e.departure_stop_id=c.departure_stop_id
      AND e.service_date=c.service_date AND e.kind='bus_approaching' AND e.delivered) AS approaching_delivered,
      EXISTS (SELECT 1 FROM public.favorite_trip_alert_delivery e WHERE e.user_id=c.user_id
      AND e.network_id=c.network_id AND e.trip_id=c.trip_id AND e.departure_stop_id=c.departure_stop_id
      AND e.service_date=c.service_date AND e.kind='trip_live_started' AND e.delivered) AS live_started_delivered
    FROM candidates c WHERE p_now BETWEEN c.scheduled_departure_at - interval '90 minutes'
      AND c.scheduled_departure_at + interval '60 minutes'
  )
  SELECT to_jsonb(e) FROM eligible e WHERE NOT e.approaching_delivered
    AND (COALESCE((e.alert_preferences->>'approaching')::boolean,true)
      OR (COALESCE((e.alert_preferences->>'live_started')::boolean,false) AND NOT e.live_started_delivered))
  ORDER BY e.user_id,e.network_id,e.trip_id,e.departure_stop_id,e.service_date
  OFFSET greatest(0,p_offset) LIMIT least(500,greatest(1,p_limit));
$$;

-- A single batched call atomically reserves events across concurrent cron runs,
-- creates the inbox exactly once and increments its badge in that transaction.
CREATE OR REPLACE FUNCTION public.claim_favorite_trip_alerts_v1(p_events jsonb)
RETURNS SETOF jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE e jsonb; event_row public.favorite_trip_alert_delivery%ROWTYPE; lease uuid; inbox uuid; badge integer;
BEGIN
  IF jsonb_typeof(p_events)<>'array' OR jsonb_array_length(p_events)>500 THEN RAISE EXCEPTION 'Invalid event batch'; END IF;
  -- Keep delivery receipts bounded independently of inbox retention.
  DELETE FROM public.favorite_trip_alert_delivery WHERE service_date < current_date-8;
  FOR e IN SELECT value FROM jsonb_array_elements(p_events) LOOP
    IF e->>'kind' NOT IN ('bus_approaching','trip_live_started')
      OR e->>'event_key' !~ ('^' || (e->>'kind') || ':v1:[0-9a-f]{64}$')
      OR (e->>'service_date')::date < current_date-2
      OR nullif(e->>'network_id','') IS NULL OR nullif(e->>'trip_id','') IS NULL THEN
      RAISE EXCEPTION 'Invalid favorite alert';
    END IF;
    INSERT INTO public.favorite_trip_alert_delivery(user_id,event_key,network_id,trip_id,departure_stop_id,service_date,kind)
      VALUES((e->>'user_id')::uuid,e->>'event_key',e->>'network_id',e->>'trip_id',e->>'departure_stop_id',
      (e->>'service_date')::date,e->>'kind') ON CONFLICT DO NOTHING;
    SELECT * INTO event_row FROM public.favorite_trip_alert_delivery
      WHERE user_id=(e->>'user_id')::uuid AND event_key=e->>'event_key' FOR UPDATE;
    IF event_row.delivered OR event_row.lease_until>now() THEN CONTINUE; END IF;
    inbox := event_row.notification_id;
    IF inbox IS NULL THEN
      INSERT INTO public.user_notifications(user_id,title,body,type,network_id,route_id,trip_id,is_read,event_key,service_date)
      VALUES(event_row.user_id,e->>'title',e->>'body',e->>'kind',e->>'network_id',e->>'route_id',e->>'trip_id',false,
        event_row.event_key,event_row.service_date)
      ON CONFLICT(user_id,event_key) DO NOTHING RETURNING id INTO inbox;
      IF inbox IS NOT NULL THEN badge := public.increment_user_badge(event_row.user_id);
      ELSE SELECT n.id INTO inbox FROM public.user_notifications n WHERE n.user_id=event_row.user_id AND n.event_key=event_row.event_key;
      END IF;
    END IF;
    SELECT COALESCE((SELECT b.count FROM public.user_badge b WHERE b.user_id=event_row.user_id),0) INTO badge;
    lease := gen_random_uuid();
    UPDATE public.favorite_trip_alert_delivery SET notification_id=inbox,lease_token=lease,lease_until=now()+interval '180 seconds'
      WHERE user_id=event_row.user_id AND event_key=event_row.event_key;
    RETURN NEXT e || jsonb_build_object('notification_id',inbox,'badge',badge,'lease_token',lease);
  END LOOP;
END;
$$;

CREATE OR REPLACE FUNCTION public.finish_favorite_trip_alerts_v1(p_results jsonb)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public, pg_temp AS $$
  UPDATE public.favorite_trip_alert_delivery d SET delivered=r.delivered,
    lease_until=CASE WHEN r.delivered THEN NULL ELSE now()+interval '30 seconds' END,lease_token=NULL
  FROM jsonb_to_recordset(p_results) AS r(user_id uuid,event_key text,lease_token uuid,delivered boolean)
  WHERE d.user_id=r.user_id AND d.event_key=r.event_key AND d.lease_token=r.lease_token;
$$;

-- Existing line subscribers retain their subscription. Per-trip opt-outs only
-- apply to the trip subscription; global preferences still filter the union.
CREATE OR REPLACE FUNCTION public.favorite_trip_event_recipients_v1(p_network text,p_trip text,p_day date,p_kind text)
RETURNS TABLE(user_id uuid) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT DISTINCT f.user_id FROM public.favorite_trips f
  WHERE f.network_id=p_network AND f.trip_id=p_trip AND p_kind IN ('delay','cancellation')
    AND COALESCE((f.alert_preferences->>p_kind)::boolean,true)
    AND (f.alert_preferences->'weekdays' IS NULL OR
      (f.alert_preferences->'weekdays') @> to_jsonb(ARRAY[extract(isodow FROM p_day)::int]))
    AND public.favorite_trip_service_runs_v1(p_network,p_trip,p_day);
$$;

REVOKE ALL ON FUNCTION public.favorite_trip_alert_candidates_v1(timestamptz,integer,integer) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.claim_favorite_trip_alerts_v1(jsonb) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.finish_favorite_trip_alerts_v1(jsonb) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.favorite_trip_event_recipients_v1(text,text,date,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.favorite_trip_alert_candidates_v1(timestamptz,integer,integer),
  public.claim_favorite_trip_alerts_v1(jsonb),public.finish_favorite_trip_alerts_v1(jsonb),
  public.favorite_trip_event_recipients_v1(text,text,date,text) TO service_role;
NOTIFY pgrst,'reload schema';
COMMIT;
