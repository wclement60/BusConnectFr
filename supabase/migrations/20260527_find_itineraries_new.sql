-- ============================================================================
-- find_itineraries_new
--
-- RPC unifiée qui calcule en UN SEUL appel les itinéraires :
--   - directs (sans correspondance)
--   - avec 1 correspondance (jointure par nom+ville, gère l'arrêt d'en face)
--   - avec 2 correspondances
--
-- Avantages vs. les 3 anciennes RPC :
--   - 1 round-trip réseau au lieu de 3
--   - CTEs partagées (valid_services, valid_trips, seg1_all, etc.)
--   - Filtres et dédoublonnage faits côté serveur, plus rien à recalculer
--     côté client (gain de RAM et de latence sur mobile)
--   - Limites globales raisonnables : max ~80 résultats triés par pertinence
-- ============================================================================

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
  -- Discriminateur : 'direct' | 'transfer' | 'transfer2'
  kind TEXT,

  -- Horaires globaux
  departure_time TEXT,
  arrival_time TEXT,
  total_duration INTEGER,

  -- Segment 1 (toujours présent)
  seg1_route_id TEXT,
  seg1_route_name TEXT,
  seg1_route_color TEXT,
  seg1_route_text_color TEXT,
  seg1_departure_time TEXT,
  seg1_arrival_time TEXT,
  seg1_duration INTEGER,
  seg1_headsign TEXT,

  -- Première correspondance (transfer + transfer2)
  transfer1_stop_id TEXT,
  transfer1_stop_name TEXT,
  transfer1_stop_city TEXT,
  wait1 INTEGER,

  -- Segment 2 (transfer + transfer2)
  seg2_route_id TEXT,
  seg2_route_name TEXT,
  seg2_route_color TEXT,
  seg2_route_text_color TEXT,
  seg2_departure_time TEXT,
  seg2_arrival_time TEXT,
  seg2_duration INTEGER,
  seg2_headsign TEXT,

  -- Deuxième correspondance (transfer2 uniquement)
  transfer2_stop_id TEXT,
  transfer2_stop_name TEXT,
  transfer2_stop_city TEXT,
  wait2 INTEGER,

  -- Segment 3 (transfer2 uniquement)
  seg3_route_id TEXT,
  seg3_route_name TEXT,
  seg3_route_color TEXT,
  seg3_route_text_color TEXT,
  seg3_departure_time TEXT,
  seg3_arrival_time TEXT,
  seg3_duration INTEGER,
  seg3_headsign TEXT
) AS $$
BEGIN
  RETURN QUERY
  WITH
  -- --------------------------------------------------------------------------
  -- Services valides à la date demandée (calendar + calendar_dates)
  -- --------------------------------------------------------------------------
  valid_services AS (
    SELECT c.service_id
    FROM calendar c
    WHERE c.network_id = p_network_id
      AND c.start_date <= p_date::date
      AND c.end_date >= p_date::date
      AND CASE p_day_of_week::integer
        WHEN 0 THEN c.sunday = true
        WHEN 1 THEN c.monday = true
        WHEN 2 THEN c.tuesday = true
        WHEN 3 THEN c.wednesday = true
        WHEN 4 THEN c.thursday = true
        WHEN 5 THEN c.friday = true
        WHEN 6 THEN c.saturday = true
        ELSE false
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

  -- --------------------------------------------------------------------------
  -- Segment 1 : tous les tronçons partant d'un arrêt d'origine
  -- --------------------------------------------------------------------------
  seg1_all AS (
    SELECT DISTINCT
      vt.trip_id,
      vt.route_id,
      r.route_short_name,
      r.route_color,
      r.route_text_color,
      vt.trip_headsign,
      st1.departure_time AS dep_time,
      st1.stop_sequence  AS dep_seq,
      st2.arrival_time   AS arr_time,
      st2.stop_sequence  AS arr_seq,
      st2.stop_id        AS to_stop_id,
      s2.stop_name       AS to_stop_name,
      COALESCE(s2.city, '') AS to_stop_city
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s2 ON st2.stop_id = s2.stop_id AND s2.network_id = p_network_id
    WHERE st1.stop_id = ANY(p_origin_stop_ids)
      AND (p_time IS NULL OR p_time = '' OR st1.departure_time >= p_time)
  ),

  -- --------------------------------------------------------------------------
  -- Segment direct : seg1 dont l'arrivée est dans la destination
  -- --------------------------------------------------------------------------
  direct_dedup AS (
    SELECT DISTINCT ON (s.route_short_name, s.dep_time, s.arr_time)
      s.route_id,
      s.route_short_name,
      s.route_color,
      s.route_text_color,
      s.trip_headsign,
      s.dep_time,
      s.arr_time,
      GREATEST(1, EXTRACT(EPOCH FROM (s.arr_time::TIME - s.dep_time::TIME))/60)::INTEGER AS duration_min
    FROM seg1_all s
    WHERE s.to_stop_id = ANY(p_destination_stop_ids)
      AND s.arr_time::TIME > s.dep_time::TIME
    ORDER BY s.route_short_name, s.dep_time, s.arr_time, s.trip_id
  ),

  direct_top AS (
    SELECT *
    FROM direct_dedup
    ORDER BY dep_time, duration_min, route_short_name
    LIMIT 40
  ),

  -- --------------------------------------------------------------------------
  -- Segment 3 : tous les tronçons arrivant à un arrêt de destination
  -- --------------------------------------------------------------------------
  segLast_all AS (
    SELECT DISTINCT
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
      st1.stop_sequence    AS dep_seq,
      st2.arrival_time     AS arr_time,
      st2.stop_sequence    AS arr_seq
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s1 ON st1.stop_id = s1.stop_id AND s1.network_id = p_network_id
    WHERE st2.stop_id = ANY(p_destination_stop_ids)
      AND st1.stop_id != ALL(p_origin_stop_ids)
      AND st1.stop_id != ALL(p_destination_stop_ids)
  ),

  -- --------------------------------------------------------------------------
  -- Itinéraires avec 1 correspondance (jointure par nom+ville)
  -- --------------------------------------------------------------------------
  seg1_for_transfer AS (
    SELECT
      route_id, route_short_name, route_color, route_text_color, trip_headsign,
      dep_time, arr_time, to_stop_id, to_stop_name, to_stop_city
    FROM seg1_all
    WHERE to_stop_id != ALL(p_origin_stop_ids)
      AND to_stop_id != ALL(p_destination_stop_ids)
  ),

  transfer_combined AS (
    SELECT
      s1.route_id              AS r1_id,
      s1.route_short_name      AS r1_name,
      s1.route_color           AS r1_color,
      s1.route_text_color      AS r1_text,
      s1.trip_headsign         AS r1_headsign,
      s1.dep_time              AS s1_dep,
      s1.arr_time              AS s1_arr,
      s1.to_stop_id            AS xfer_stop,
      s1.to_stop_name          AS xfer_name,
      s1.to_stop_city          AS xfer_city,
      s2.route_id              AS r2_id,
      s2.route_short_name      AS r2_name,
      s2.route_color           AS r2_color,
      s2.route_text_color      AS r2_text,
      s2.trip_headsign         AS r2_headsign,
      s2.dep_time              AS s2_dep,
      s2.arr_time              AS s2_arr,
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
    SELECT DISTINCT ON (c.r1_name, c.s1_dep, c.r2_name)
      c.*
    FROM transfer_combined c
    ORDER BY c.r1_name, c.s1_dep, c.r2_name, c.seg2_dur ASC, c.total_min ASC
  ),

  -- Filtre serveur : on jette les corresp. dominées par un direct (même horaires)
  transfer_filtered AS (
    SELECT t.*
    FROM transfer_dedup t
    WHERE NOT EXISTS (
      SELECT 1 FROM direct_dedup d
      WHERE d.dep_time <= t.s1_dep
        AND d.arr_time <= t.s2_arr
    )
  ),

  transfer_top AS (
    SELECT *
    FROM transfer_filtered
    ORDER BY s1_dep, total_min, r1_name, r2_name
    LIMIT 40
  ),

  -- --------------------------------------------------------------------------
  -- Itinéraires avec 2 correspondances
  -- --------------------------------------------------------------------------
  hub1_stops AS (
    SELECT DISTINCT to_stop_name AS name, to_stop_city AS city FROM seg1_for_transfer
  ),
  hub2_stops AS (
    SELECT DISTINCT from_stop_name AS name, from_stop_city AS city FROM segLast_all
  ),

  seg_mid AS (
    SELECT DISTINCT
      r.route_short_name,
      r.route_color,
      r.route_text_color,
      vt.route_id,
      vt.trip_headsign,
      s1.stop_name         AS from_stop,
      COALESCE(s1.city,'') AS from_city,
      st1.departure_time,
      s2.stop_name         AS to_stop,
      COALESCE(s2.city,'') AS to_city,
      st2.arrival_time
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s1 ON st1.stop_id = s1.stop_id AND s1.network_id = p_network_id
    JOIN stops s2 ON st2.stop_id = s2.stop_id AND s2.network_id = p_network_id
    WHERE EXISTS (
      SELECT 1 FROM hub1_stops h1
      WHERE s1.stop_name = h1.name AND COALESCE(s1.city,'') = h1.city
    )
    AND EXISTS (
      SELECT 1 FROM hub2_stops h2
      WHERE s2.stop_name = h2.name AND COALESCE(s2.city,'') = h2.city
    )
    AND s1.stop_name != s2.stop_name
  ),

  -- Routes qui depuis un hub1 atteignent un hub2 sans changer (anti-correspondance inutile)
  route_hub1_reachable AS (
    SELECT DISTINCT
      r.route_short_name,
      s1.stop_name         AS from_hub,
      COALESCE(s1.city,'') AS from_city,
      s2.stop_name         AS to_stop,
      COALESCE(s2.city,'') AS to_city
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s1 ON st1.stop_id = s1.stop_id AND s1.network_id = p_network_id
    JOIN stops s2 ON st2.stop_id = s2.stop_id AND s2.network_id = p_network_id
    WHERE EXISTS (
      SELECT 1 FROM hub1_stops h1
      WHERE s1.stop_name = h1.name AND COALESCE(s1.city,'') = h1.city
    )
  ),

  transfer2_combined AS (
    SELECT
      s1.route_id          AS r1_id,
      s1.route_short_name  AS r1_name,
      s1.route_color       AS r1_color,
      s1.route_text_color  AS r1_text,
      s1.trip_headsign     AS r1_headsign,
      s1.dep_time          AS s1_dep,
      s1.arr_time          AS s1_arr,
      s1.to_stop_id        AS xfer1_id,
      s1.to_stop_name      AS xfer1_name,
      s1.to_stop_city      AS xfer1_city,
      sm.route_id          AS r2_id,
      sm.route_short_name  AS r2_name,
      sm.route_color       AS r2_color,
      sm.route_text_color  AS r2_text,
      sm.trip_headsign     AS r2_headsign,
      sm.departure_time    AS s2_dep,
      sm.arrival_time      AS s2_arr,
      sm.to_stop           AS xfer2_name,
      sm.to_city           AS xfer2_city,
      s3.route_id          AS r3_id,
      s3.route_short_name  AS r3_name,
      s3.route_color       AS r3_color,
      s3.route_text_color  AS r3_text,
      s3.trip_headsign     AS r3_headsign,
      s3.from_stop_id      AS xfer2_id_real,
      s3.dep_time          AS s3_dep,
      s3.arr_time          AS s3_arr,
      EXTRACT(EPOCH FROM (s3.arr_time::TIME - s1.dep_time::TIME))/60 AS total_min,
      EXTRACT(EPOCH FROM (sm.departure_time::TIME - s1.arr_time::TIME))/60 AS wait1_min,
      EXTRACT(EPOCH FROM (s3.dep_time::TIME - sm.arrival_time::TIME))/60 AS wait2_min
    FROM seg1_for_transfer s1
    JOIN seg_mid sm        ON s1.to_stop_name = sm.from_stop AND s1.to_stop_city = sm.from_city
    JOIN segLast_all s3    ON sm.to_stop = s3.from_stop_name AND sm.to_city = s3.from_stop_city
    WHERE (s1.route_id != sm.route_id OR s1.trip_headsign != sm.trip_headsign)
      AND (sm.route_id != s3.route_id OR sm.trip_headsign != s3.trip_headsign)
      AND sm.departure_time::TIME > s1.arr_time::TIME
      AND s3.dep_time::TIME > sm.arrival_time::TIME
      AND EXTRACT(EPOCH FROM (sm.departure_time::TIME - s1.arr_time::TIME))/60 BETWEEN 2 AND 60
      AND EXTRACT(EPOCH FROM (s3.dep_time::TIME - sm.arrival_time::TIME))/60 BETWEEN 2 AND 60
      AND NOT EXISTS (
        SELECT 1 FROM route_hub1_reachable rr
        WHERE rr.route_short_name = s1.route_short_name
          AND rr.from_hub  = s1.to_stop_name
          AND rr.from_city = s1.to_stop_city
          AND rr.to_stop   = sm.to_stop
          AND rr.to_city   = sm.to_city
      )
  ),

  transfer2_dedup AS (
    SELECT DISTINCT ON (c.r1_name, c.s1_dep, c.r2_name, c.r3_name)
      c.*
    FROM transfer2_combined c
    ORDER BY c.r1_name, c.s1_dep, c.r2_name, c.r3_name, c.total_min ASC
  ),

  -- On vire les 2-corresp. dominées par un direct ou un 1-corresp.
  transfer2_filtered AS (
    SELECT t.*
    FROM transfer2_dedup t
    WHERE NOT EXISTS (
      SELECT 1 FROM direct_dedup d
      WHERE d.dep_time <= t.s1_dep AND d.arr_time <= t.s3_arr
    )
    AND NOT EXISTS (
      SELECT 1 FROM transfer_filtered tr
      WHERE tr.s1_dep <= t.s1_dep AND tr.s2_arr <= t.s3_arr
    )
  ),

  transfer2_top AS (
    SELECT *
    FROM transfer2_filtered
    ORDER BY s1_dep, total_min
    LIMIT 20
  )

  -- --------------------------------------------------------------------------
  -- Concaténation finale : direct + 1 corresp. + 2 corresp.
  -- --------------------------------------------------------------------------
  SELECT
    'direct'::TEXT                                  AS kind,
    d.dep_time::TEXT                                AS departure_time,
    d.arr_time::TEXT                                AS arrival_time,
    d.duration_min                                  AS total_duration,
    d.route_id::TEXT                                AS seg1_route_id,
    d.route_short_name::TEXT                        AS seg1_route_name,
    d.route_color::TEXT                             AS seg1_route_color,
    d.route_text_color::TEXT                        AS seg1_route_text_color,
    d.dep_time::TEXT                                AS seg1_departure_time,
    d.arr_time::TEXT                                AS seg1_arrival_time,
    d.duration_min                                  AS seg1_duration,
    d.trip_headsign::TEXT                           AS seg1_headsign,
    NULL::TEXT                                      AS transfer1_stop_id,
    NULL::TEXT                                      AS transfer1_stop_name,
    NULL::TEXT                                      AS transfer1_stop_city,
    NULL::INTEGER                                   AS wait1,
    NULL::TEXT                                      AS seg2_route_id,
    NULL::TEXT                                      AS seg2_route_name,
    NULL::TEXT                                      AS seg2_route_color,
    NULL::TEXT                                      AS seg2_route_text_color,
    NULL::TEXT                                      AS seg2_departure_time,
    NULL::TEXT                                      AS seg2_arrival_time,
    NULL::INTEGER                                   AS seg2_duration,
    NULL::TEXT                                      AS seg2_headsign,
    NULL::TEXT                                      AS transfer2_stop_id,
    NULL::TEXT                                      AS transfer2_stop_name,
    NULL::TEXT                                      AS transfer2_stop_city,
    NULL::INTEGER                                   AS wait2,
    NULL::TEXT                                      AS seg3_route_id,
    NULL::TEXT                                      AS seg3_route_name,
    NULL::TEXT                                      AS seg3_route_color,
    NULL::TEXT                                      AS seg3_route_text_color,
    NULL::TEXT                                      AS seg3_departure_time,
    NULL::TEXT                                      AS seg3_arrival_time,
    NULL::INTEGER                                   AS seg3_duration,
    NULL::TEXT                                      AS seg3_headsign
  FROM direct_top d

  UNION ALL

  SELECT
    'transfer'::TEXT                                AS kind,
    t.s1_dep::TEXT                                  AS departure_time,
    t.s2_arr::TEXT                                  AS arrival_time,
    GREATEST(1, t.total_min)::INTEGER               AS total_duration,
    t.r1_id::TEXT                                   AS seg1_route_id,
    t.r1_name::TEXT                                 AS seg1_route_name,
    t.r1_color::TEXT                                AS seg1_route_color,
    t.r1_text::TEXT                                 AS seg1_route_text_color,
    t.s1_dep::TEXT                                  AS seg1_departure_time,
    t.s1_arr::TEXT                                  AS seg1_arrival_time,
    GREATEST(1, EXTRACT(EPOCH FROM (t.s1_arr::TIME - t.s1_dep::TIME))/60)::INTEGER AS seg1_duration,
    t.r1_headsign::TEXT                             AS seg1_headsign,
    t.xfer_stop::TEXT                               AS transfer1_stop_id,
    t.xfer_name::TEXT                               AS transfer1_stop_name,
    t.xfer_city::TEXT                               AS transfer1_stop_city,
    GREATEST(1, t.wait_min)::INTEGER                AS wait1,
    t.r2_id::TEXT                                   AS seg2_route_id,
    t.r2_name::TEXT                                 AS seg2_route_name,
    t.r2_color::TEXT                                AS seg2_route_color,
    t.r2_text::TEXT                                 AS seg2_route_text_color,
    t.s2_dep::TEXT                                  AS seg2_departure_time,
    t.s2_arr::TEXT                                  AS seg2_arrival_time,
    GREATEST(1, EXTRACT(EPOCH FROM (t.s2_arr::TIME - t.s2_dep::TIME))/60)::INTEGER AS seg2_duration,
    t.r2_headsign::TEXT                             AS seg2_headsign,
    NULL::TEXT, NULL::TEXT, NULL::TEXT, NULL::INTEGER,
    NULL::TEXT, NULL::TEXT, NULL::TEXT, NULL::TEXT,
    NULL::TEXT, NULL::TEXT, NULL::INTEGER, NULL::TEXT
  FROM transfer_top t

  UNION ALL

  SELECT
    'transfer2'::TEXT                               AS kind,
    t.s1_dep::TEXT                                  AS departure_time,
    t.s3_arr::TEXT                                  AS arrival_time,
    GREATEST(1, t.total_min)::INTEGER               AS total_duration,
    t.r1_id::TEXT                                   AS seg1_route_id,
    t.r1_name::TEXT                                 AS seg1_route_name,
    t.r1_color::TEXT                                AS seg1_route_color,
    t.r1_text::TEXT                                 AS seg1_route_text_color,
    t.s1_dep::TEXT                                  AS seg1_departure_time,
    t.s1_arr::TEXT                                  AS seg1_arrival_time,
    GREATEST(1, EXTRACT(EPOCH FROM (t.s1_arr::TIME - t.s1_dep::TIME))/60)::INTEGER AS seg1_duration,
    t.r1_headsign::TEXT                             AS seg1_headsign,
    t.xfer1_id::TEXT                                AS transfer1_stop_id,
    t.xfer1_name::TEXT                              AS transfer1_stop_name,
    t.xfer1_city::TEXT                              AS transfer1_stop_city,
    GREATEST(1, t.wait1_min)::INTEGER               AS wait1,
    t.r2_id::TEXT                                   AS seg2_route_id,
    t.r2_name::TEXT                                 AS seg2_route_name,
    t.r2_color::TEXT                                AS seg2_route_color,
    t.r2_text::TEXT                                 AS seg2_route_text_color,
    t.s2_dep::TEXT                                  AS seg2_departure_time,
    t.s2_arr::TEXT                                  AS seg2_arrival_time,
    GREATEST(1, EXTRACT(EPOCH FROM (t.s2_arr::TIME - t.s2_dep::TIME))/60)::INTEGER AS seg2_duration,
    t.r2_headsign::TEXT                             AS seg2_headsign,
    t.xfer2_id_real::TEXT                           AS transfer2_stop_id,
    t.xfer2_name::TEXT                              AS transfer2_stop_name,
    t.xfer2_city::TEXT                              AS transfer2_stop_city,
    GREATEST(1, t.wait2_min)::INTEGER               AS wait2,
    t.r3_id::TEXT                                   AS seg3_route_id,
    t.r3_name::TEXT                                 AS seg3_route_name,
    t.r3_color::TEXT                                AS seg3_route_color,
    t.r3_text::TEXT                                 AS seg3_route_text_color,
    t.s3_dep::TEXT                                  AS seg3_departure_time,
    t.s3_arr::TEXT                                  AS seg3_arrival_time,
    GREATEST(1, EXTRACT(EPOCH FROM (t.s3_arr::TIME - t.s3_dep::TIME))/60)::INTEGER AS seg3_duration,
    t.r3_headsign::TEXT                             AS seg3_headsign
  FROM transfer2_top t

  ORDER BY departure_time, total_duration
  LIMIT p_max_results;

END;
$$ LANGUAGE plpgsql;

-- Permissions standard pour les rôles Supabase
GRANT EXECUTE ON FUNCTION find_itineraries_new(TEXT, TEXT[], TEXT[], TEXT, TEXT, TEXT, INTEGER)
  TO anon, authenticated, service_role;
