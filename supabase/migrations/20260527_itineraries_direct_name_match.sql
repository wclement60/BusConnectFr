-- Les trajets directs doivent matcher la destination comme les correspondances :
-- par nom + ville (quais en face), pas uniquement par stop_id.

DROP FUNCTION IF EXISTS find_itineraries_new(TEXT, TEXT[], TEXT[], TEXT, TEXT, TEXT, INTEGER);

CREATE OR REPLACE FUNCTION find_itineraries_new(
  p_network_id TEXT,
  p_origin_stop_ids TEXT[],
  p_destination_stop_ids TEXT[],
  p_date TEXT,
  p_time TEXT,
  p_day_of_week TEXT,
  p_max_results INTEGER DEFAULT 60
)
RETURNS TABLE (
  kind TEXT,
  departure_time TEXT,
  arrival_time TEXT,
  total_duration INTEGER,
  seg1_route_id TEXT,
  seg1_route_name TEXT,
  seg1_route_color TEXT,
  seg1_route_text_color TEXT,
  seg1_departure_time TEXT,
  seg1_arrival_time TEXT,
  seg1_duration INTEGER,
  seg1_headsign TEXT,
  transfer1_stop_id TEXT,
  transfer1_stop_name TEXT,
  transfer1_stop_city TEXT,
  wait1 INTEGER,
  seg2_route_id TEXT,
  seg2_route_name TEXT,
  seg2_route_color TEXT,
  seg2_route_text_color TEXT,
  seg2_departure_time TEXT,
  seg2_arrival_time TEXT,
  seg2_duration INTEGER,
  seg2_headsign TEXT
)
LANGUAGE plpgsql
SET statement_timeout TO '60s'
AS $$
BEGIN
  RETURN QUERY
  WITH
  -- Points de départ / d'arrivée choisis par l'utilisateur (pour matcher nom+ville)
  origin_points AS (
    SELECT DISTINCT s.stop_name, COALESCE(s.city, '') AS city
    FROM stops s
    WHERE s.network_id = p_network_id
      AND s.stop_id = ANY(p_origin_stop_ids)
  ),
  dest_points AS (
    SELECT DISTINCT s.stop_name, COALESCE(s.city, '') AS city
    FROM stops s
    WHERE s.network_id = p_network_id
      AND s.stop_id = ANY(p_destination_stop_ids)
  ),

  valid_services AS (
    SELECT c.service_id
    FROM calendar c
    WHERE c.network_id = p_network_id
      AND c.start_date <= p_date::date
      AND c.end_date >= p_date::date
      AND CASE p_day_of_week::integer
        WHEN 0 THEN c.sunday = true  WHEN 1 THEN c.monday = true
        WHEN 2 THEN c.tuesday = true WHEN 3 THEN c.wednesday = true
        WHEN 4 THEN c.thursday = true WHEN 5 THEN c.friday = true
        WHEN 6 THEN c.saturday = true ELSE false
      END
      AND NOT EXISTS (
        SELECT 1 FROM calendar_dates cd
        WHERE cd.service_id = c.service_id
          AND cd.network_id = c.network_id
          AND cd.date = p_date::date
          AND cd.exception_type = 2
      )
    UNION
    SELECT cd.service_id
    FROM calendar_dates cd
    WHERE cd.network_id = p_network_id
      AND cd.date = p_date::date
      AND cd.exception_type = 1
  ),

  valid_trips AS (
    SELECT t.trip_id, t.route_id, t.trip_headsign
    FROM trips t
    JOIN valid_services vs ON t.service_id = vs.service_id
    JOIN routes r ON t.route_id = r.route_id AND r.network_id = p_network_id
    WHERE t.network_id = p_network_id
      AND (r.etat IS NULL OR r.etat = 1)
  ),

  seg1_all AS (
    SELECT
      vt.trip_id,
      vt.route_id,
      r.route_short_name,
      r.route_color,
      r.route_text_color,
      vt.trip_headsign,
      st1.departure_time AS dep_time,
      st2.arrival_time   AS arr_time,
      st2.stop_id        AS to_stop_id,
      s2.stop_name       AS to_stop_name,
      COALESCE(s2.city, '') AS to_stop_city
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s1 ON st1.stop_id = s1.stop_id AND s1.network_id = p_network_id
    JOIN stops s2 ON st2.stop_id = s2.stop_id AND s2.network_id = p_network_id
    WHERE (
      st1.stop_id = ANY(p_origin_stop_ids)
      OR EXISTS (
        SELECT 1 FROM origin_points op
        WHERE s1.stop_name = op.stop_name AND COALESCE(s1.city, '') = op.city
      )
    )
      AND (p_time IS NULL OR p_time = '' OR st1.departure_time >= p_time)
  ),

  -- Direct : même trip, destination = un des arrêts choisis OU même nom+ville (quais)
  direct_dedup AS (
    SELECT DISTINCT ON (s.route_short_name, s.dep_time, s.arr_time)
      s.route_id, s.route_short_name, s.route_color, s.route_text_color,
      s.trip_headsign, s.dep_time, s.arr_time,
      GREATEST(1, EXTRACT(EPOCH FROM (s.arr_time::TIME - s.dep_time::TIME))/60)::INTEGER AS duration_min
    FROM seg1_all s
    WHERE (
      s.to_stop_id = ANY(p_destination_stop_ids)
      OR EXISTS (
        SELECT 1 FROM dest_points dp
        WHERE s.to_stop_name = dp.stop_name AND s.to_stop_city = dp.city
      )
    )
      AND s.arr_time::TIME > s.dep_time::TIME
    ORDER BY s.route_short_name, s.dep_time, s.arr_time, s.trip_id
  ),

  direct_top AS (
    SELECT * FROM direct_dedup
    ORDER BY dep_time, duration_min
    LIMIT 30
  ),

  segLast_all AS (
    SELECT
      vt.trip_id,
      vt.route_id,
      r.route_short_name,
      r.route_color,
      r.route_text_color,
      vt.trip_headsign,
      st1.stop_id          AS from_stop_id,
      s1.stop_name         AS from_stop_name,
      COALESCE(s1.city,'') AS from_stop_city,
      st1.departure_time   AS dep_time,
      st2.arrival_time     AS arr_time
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s1 ON st1.stop_id = s1.stop_id AND s1.network_id = p_network_id
    WHERE (
      st2.stop_id = ANY(p_destination_stop_ids)
      OR EXISTS (
        SELECT 1 FROM dest_points dp
        WHERE s1.stop_name = dp.stop_name AND COALESCE(s1.city, '') = dp.city
      )
    )
      AND st1.stop_id != ALL(p_origin_stop_ids)
      AND st1.stop_id != ALL(p_destination_stop_ids)
  ),

  seg1_for_transfer AS (
    SELECT * FROM seg1_all
    WHERE to_stop_id != ALL(p_origin_stop_ids)
      AND to_stop_id != ALL(p_destination_stop_ids)
      AND NOT EXISTS (
        SELECT 1 FROM origin_points op
        WHERE to_stop_name = op.stop_name AND to_stop_city = op.city
      )
      AND NOT EXISTS (
        SELECT 1 FROM dest_points dp
        WHERE to_stop_name = dp.stop_name AND to_stop_city = dp.city
      )
  ),

  transfer_combined AS (
    SELECT
      s1.route_id AS r1_id, s1.route_short_name AS r1_name, s1.route_color AS r1_color,
      s1.route_text_color AS r1_text, s1.trip_headsign AS r1_headsign,
      s1.dep_time AS s1_dep, s1.arr_time AS s1_arr,
      s1.to_stop_id AS xfer_stop, s1.to_stop_name AS xfer_name, s1.to_stop_city AS xfer_city,
      s2.route_id AS r2_id, s2.route_short_name AS r2_name, s2.route_color AS r2_color,
      s2.route_text_color AS r2_text, s2.trip_headsign AS r2_headsign,
      s2.dep_time AS s2_dep, s2.arr_time AS s2_arr,
      EXTRACT(EPOCH FROM (s2.dep_time::TIME - s1.arr_time::TIME))/60 AS wait_min,
      EXTRACT(EPOCH FROM (s2.arr_time::TIME - s1.dep_time::TIME))/60 AS total_min,
      EXTRACT(EPOCH FROM (s2.arr_time::TIME - s2.dep_time::TIME))/60 AS seg2_dur
    FROM seg1_for_transfer s1
    JOIN segLast_all s2 ON s1.to_stop_name = s2.from_stop_name AND s1.to_stop_city = s2.from_stop_city
    WHERE (s1.route_id != s2.route_id OR s1.trip_headsign != s2.trip_headsign)
      AND s2.dep_time::TIME > s1.arr_time::TIME
      AND EXTRACT(EPOCH FROM (s2.dep_time::TIME - s1.arr_time::TIME))/60 BETWEEN 2 AND 45
  ),

  transfer_dedup AS (
    SELECT DISTINCT ON (c.r1_name, c.s1_dep, c.r2_name) c.*
    FROM transfer_combined c
    ORDER BY c.r1_name, c.s1_dep, c.r2_name, c.seg2_dur ASC, c.total_min ASC
  ),

  transfer_filtered AS (
    SELECT t.* FROM transfer_dedup t
    WHERE NOT EXISTS (
      SELECT 1 FROM direct_dedup d
      WHERE d.dep_time <= t.s1_dep AND d.arr_time <= t.s2_arr
    )
  ),

  transfer_top AS (
    SELECT * FROM transfer_filtered
    ORDER BY s1_dep, total_min
    LIMIT 30
  ),

  combined AS (
    SELECT
      'direct'::TEXT AS kind,
      d.dep_time::TEXT AS departure_time,
      d.arr_time::TEXT AS arrival_time,
      d.duration_min AS total_duration,
      d.route_id::TEXT AS seg1_route_id,
      d.route_short_name::TEXT AS seg1_route_name,
      d.route_color::TEXT AS seg1_route_color,
      d.route_text_color::TEXT AS seg1_route_text_color,
      d.dep_time::TEXT AS seg1_departure_time,
      d.arr_time::TEXT AS seg1_arrival_time,
      d.duration_min AS seg1_duration,
      d.trip_headsign::TEXT AS seg1_headsign,
      NULL::TEXT AS transfer1_stop_id,
      NULL::TEXT AS transfer1_stop_name,
      NULL::TEXT AS transfer1_stop_city,
      NULL::INTEGER AS wait1,
      NULL::TEXT AS seg2_route_id,
      NULL::TEXT AS seg2_route_name,
      NULL::TEXT AS seg2_route_color,
      NULL::TEXT AS seg2_route_text_color,
      NULL::TEXT AS seg2_departure_time,
      NULL::TEXT AS seg2_arrival_time,
      NULL::INTEGER AS seg2_duration,
      NULL::TEXT AS seg2_headsign
    FROM direct_top d

    UNION ALL

    SELECT
      'transfer'::TEXT,
      t.s1_dep::TEXT,
      t.s2_arr::TEXT,
      GREATEST(1, t.total_min)::INTEGER,
      t.r1_id::TEXT,
      t.r1_name::TEXT,
      t.r1_color::TEXT,
      t.r1_text::TEXT,
      t.s1_dep::TEXT,
      t.s1_arr::TEXT,
      GREATEST(1, EXTRACT(EPOCH FROM (t.s1_arr::TIME - t.s1_dep::TIME))/60)::INTEGER,
      t.r1_headsign::TEXT,
      t.xfer_stop::TEXT,
      t.xfer_name::TEXT,
      t.xfer_city::TEXT,
      GREATEST(1, t.wait_min)::INTEGER,
      t.r2_id::TEXT,
      t.r2_name::TEXT,
      t.r2_color::TEXT,
      t.r2_text::TEXT,
      t.s2_dep::TEXT,
      t.s2_arr::TEXT,
      GREATEST(1, EXTRACT(EPOCH FROM (t.s2_arr::TIME - t.s2_dep::TIME))/60)::INTEGER,
      t.r2_headsign::TEXT
    FROM transfer_top t
  )

  SELECT
    c.kind,
    c.departure_time,
    c.arrival_time,
    c.total_duration,
    c.seg1_route_id,
    c.seg1_route_name,
    c.seg1_route_color,
    c.seg1_route_text_color,
    c.seg1_departure_time,
    c.seg1_arrival_time,
    c.seg1_duration,
    c.seg1_headsign,
    c.transfer1_stop_id,
    c.transfer1_stop_name,
    c.transfer1_stop_city,
    c.wait1,
    c.seg2_route_id,
    c.seg2_route_name,
    c.seg2_route_color,
    c.seg2_route_text_color,
    c.seg2_departure_time,
    c.seg2_arrival_time,
    c.seg2_duration,
    c.seg2_headsign
  FROM combined c
  ORDER BY c.departure_time, c.total_duration
  LIMIT p_max_results;
END;
$$;

GRANT EXECUTE ON FUNCTION find_itineraries_new(TEXT, TEXT[], TEXT[], TEXT, TEXT, TEXT, INTEGER)
  TO anon, authenticated, service_role;
