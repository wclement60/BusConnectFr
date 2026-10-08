-- Additive notification adapters. Apply BEFORE deploying the new workers.
-- Existing tables/RLS, v1 RPCs, triggers, subscriptions and delivery keys stay intact.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

CREATE OR REPLACE FUNCTION public.favorite_trip_alert_candidates_legacy_v2(
  p_excluded_networks text[],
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
      WHERE NOT (f.network_id=ANY(p_excluded_networks)) AND s.network_id=f.network_id AND s.trip_id=f.trip_id AND s.stop_id=f.departure_stop_id
      AND s.departure_time::text ~ '^[0-9]{1,2}:[0-5][0-9](:[0-5][0-9])?$'
      AND ((SELECT count(*) FROM public.stop_times duplicate WHERE duplicate.network_id=s.network_id
        AND duplicate.trip_id=s.trip_id AND duplicate.stop_id=s.stop_id)=1
        OR CASE WHEN f.scheduled_departure_time ~ '^[0-9]{1,2}:[0-5][0-9](:[0-5][0-9])?$' THEN
          split_part(s.departure_time::text,':',1)::int=split_part(f.scheduled_departure_time,':',1)::int
          AND split_part(s.departure_time::text,':',2)::int=split_part(f.scheduled_departure_time,':',2)::int ELSE false END)
      HAVING count(*)=1
    ) st ON true
    WHERE NOT (f.network_id=ANY(p_excluded_networks)) AND (COALESCE((f.alert_preferences->>'approaching')::boolean,true)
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


-- User/account authorization is still performed by SQL. Static service-day and
-- boarding validation moves to the pinned public GTFS API in the worker.
CREATE OR REPLACE FUNCTION public.favorite_trip_external_subscriptions_v1(
  p_networks text[], p_now timestamptz DEFAULT now(), p_offset integer DEFAULT 0, p_limit integer DEFAULT 500
) RETURNS SETOF jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT to_jsonb(f) FROM public.favorite_trips f
  JOIN public.user_preferences p ON p.user_id=f.user_id AND p.notify_bus_approaching=true
  JOIN public.users u ON u.id=f.user_id AND u.connect_plus_expires_at>p_now
  WHERE f.network_id=ANY(p_networks)
    AND (COALESCE((f.alert_preferences->>'approaching')::boolean,true)
      OR COALESCE((f.alert_preferences->>'live_started')::boolean,false))
    AND (f.alert_preferences->'weekdays' IS NULL OR jsonb_array_length(f.alert_preferences->'weekdays')>0)
  ORDER BY f.user_id,f.network_id,f.trip_id,f.departure_stop_id,f.id
  OFFSET greatest(0,p_offset) LIMIT least(500,greatest(1,p_limit));
$$;

-- Caller must prove service membership via /trip-service before invoking this
-- service_role-only RPC. Global preferences are still applied by the handler.
CREATE OR REPLACE FUNCTION public.favorite_trip_external_recipients_v1(p_network text,p_trip text,p_day date,p_kind text)
RETURNS TABLE(user_id uuid) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT DISTINCT f.user_id FROM public.favorite_trips f
  WHERE f.network_id=p_network AND f.trip_id=p_trip AND p_kind IN ('delay','cancellation')
    AND COALESCE((f.alert_preferences->>p_kind)::boolean,true)
    AND (f.alert_preferences->'weekdays' IS NULL OR
      (f.alert_preferences->'weekdays') @> to_jsonb(ARRAY[extract(isodow FROM p_day)::int]));
$$;

REVOKE ALL ON FUNCTION public.favorite_trip_alert_candidates_legacy_v2(text[],timestamptz,integer,integer),
  public.favorite_trip_external_subscriptions_v1(text[],timestamptz,integer,integer),
  public.favorite_trip_external_recipients_v1(text,text,date,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.favorite_trip_alert_candidates_legacy_v2(text[],timestamptz,integer,integer),
  public.favorite_trip_external_subscriptions_v1(text[],timestamptz,integer,integer),
  public.favorite_trip_external_recipients_v1(text,text,date,text) TO service_role;
NOTIFY pgrst,'reload schema';
COMMIT;
