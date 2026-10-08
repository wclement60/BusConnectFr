-- Correction pour les correspondances avec arrêts en face (même nom, même ville, stop_id différent)
-- Pour les itinéraires avec 1 correspondance

DROP FUNCTION IF EXISTS find_itineraries_with_transfer(TEXT, TEXT[], TEXT[], TEXT, TEXT, TEXT);

CREATE OR REPLACE FUNCTION find_itineraries_with_transfer(
  p_network_id TEXT,
  p_origin_stop_ids TEXT[],
  p_destination_stop_ids TEXT[],
  p_date TEXT,
  p_time TEXT,
  p_day_of_week TEXT
)
RETURNS TABLE (
  segment1_route_id TEXT,
  segment1_route_name TEXT,
  segment1_route_long_name TEXT,
  segment1_route_color TEXT,
  segment1_route_text_color TEXT,
  segment1_departure_time TEXT,
  segment1_arrival_time TEXT,
  segment1_duration INTEGER,
  segment1_headsign TEXT,
  transfer_stop_id TEXT,
  transfer_stop_name TEXT,
  transfer_stop_city TEXT,
  segment2_route_id TEXT,
  segment2_route_name TEXT,
  segment2_route_long_name TEXT,
  segment2_route_color TEXT,
  segment2_route_text_color TEXT,
  segment2_departure_time TEXT,
  segment2_arrival_time TEXT,
  segment2_duration INTEGER,
  segment2_headsign TEXT,
  wait_time INTEGER,
  total_duration INTEGER
) AS $$
BEGIN
  RETURN QUERY
  WITH 
  -- Services valides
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
  
  -- Trips valides
  valid_trips AS (
    SELECT t.trip_id, t.route_id, t.trip_headsign
    FROM trips t
    JOIN valid_services vs ON t.service_id = vs.service_id
    JOIN routes r ON t.route_id = r.route_id AND r.network_id = p_network_id
    WHERE t.network_id = p_network_id
      AND (r.etat IS NULL OR r.etat = 1)
  ),
  
  -- SEGMENT 1: Depuis l'origine vers TOUS les arrêts possibles
  -- On stocke nom+ville pour permettre la correspondance avec l'arrêt d'en face
  seg1 AS (
    SELECT DISTINCT
      vt.route_id,
      r.route_short_name,
      r.route_long_name,
      r.route_color,
      r.route_text_color,
      vt.trip_headsign,
      st1.departure_time AS dep_time,
      st2.stop_id AS xfer_stop,
      s2.stop_name AS xfer_name,
      COALESCE(s2.city, '') AS xfer_city,
      st2.arrival_time AS arr_time
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s2 ON st2.stop_id = s2.stop_id AND s2.network_id = p_network_id
    WHERE st1.stop_id = ANY(p_origin_stop_ids)
      AND st2.stop_id != ALL(p_origin_stop_ids)
      AND st2.stop_id != ALL(p_destination_stop_ids)
      AND (p_time IS NULL OR p_time = '' OR st1.departure_time >= p_time)
  ),
  
  -- SEGMENT 2: Depuis TOUS les arrêts intermédiaires vers la destination
  seg2 AS (
    SELECT DISTINCT
      vt.route_id,
      r.route_short_name,
      r.route_long_name,
      r.route_color,
      r.route_text_color,
      vt.trip_headsign,
      st1.stop_id AS xfer_stop,
      s1.stop_name AS xfer_name,
      COALESCE(s1.city, '') AS xfer_city,
      st1.departure_time AS dep_time,
      st2.arrival_time AS arr_time
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s1 ON st1.stop_id = s1.stop_id AND s1.network_id = p_network_id
    WHERE st2.stop_id = ANY(p_destination_stop_ids)
      AND st1.stop_id != ALL(p_origin_stop_ids)
      AND st1.stop_id != ALL(p_destination_stop_ids)
  ),
  
  -- Combinaisons valides - JOINTURE SUR NOM + VILLE (permet arrêt d'en face)
  combined AS (
    SELECT 
      s1.route_id AS r1_id,
      s1.route_short_name AS r1_name,
      s1.route_long_name AS r1_long,
      s1.route_color AS r1_color,
      s1.route_text_color AS r1_text,
      s1.trip_headsign AS r1_headsign,
      s1.dep_time AS s1_dep,
      s1.arr_time AS s1_arr,
      s1.xfer_stop,
      s1.xfer_name,
      s1.xfer_city,
      s2.route_id AS r2_id,
      s2.route_short_name AS r2_name,
      s2.route_long_name AS r2_long,
      s2.route_color AS r2_color,
      s2.route_text_color AS r2_text,
      s2.trip_headsign AS r2_headsign,
      s2.dep_time AS s2_dep,
      s2.arr_time AS s2_arr,
      EXTRACT(EPOCH FROM (s2.dep_time::TIME - s1.arr_time::TIME))/60 AS wait_min,
      EXTRACT(EPOCH FROM (s2.arr_time::TIME - s1.dep_time::TIME))/60 AS total_min
    FROM seg1 s1
    -- JOINTURE PAR NOM+VILLE (pas par stop_id) - permet de prendre l'arrêt d'en face
    JOIN seg2 s2 ON s1.xfer_name = s2.xfer_name AND s1.xfer_city = s2.xfer_city
    -- Lignes différentes OU même ligne mais direction différente (demi-tour au terminus)
    WHERE (s1.route_id != s2.route_id OR s1.trip_headsign != s2.trip_headsign)
      AND s2.dep_time::TIME > s1.arr_time::TIME
      -- Temps d'attente entre 2 et 45 min (2 min pour traverser la rue)
      AND EXTRACT(EPOCH FROM (s2.dep_time::TIME - s1.arr_time::TIME))/60 BETWEEN 2 AND 45
  ),
  
  -- Calculer la durée du segment 2
  combined_with_seg2_duration AS (
    SELECT 
      c.*,
      EXTRACT(EPOCH FROM (c.s2_arr::TIME - c.s2_dep::TIME))/60 AS seg2_duration
    FROM combined c
  ),
  
  -- Dédoublonner : préférer la correspondance où le SEGMENT 2 est le plus COURT
  deduplicated AS (
    SELECT DISTINCT ON (c.r1_name, c.s1_dep, c.r2_name)
      c.r1_id,
      c.r1_name,
      c.r1_long,
      c.r1_color,
      c.r1_text,
      c.r1_headsign,
      c.s1_dep,
      c.s1_arr,
      c.xfer_stop,
      c.xfer_name,
      c.xfer_city,
      c.r2_id,
      c.r2_name,
      c.r2_long,
      c.r2_color,
      c.r2_text,
      c.r2_headsign,
      c.s2_dep,
      c.s2_arr,
      c.wait_min,
      c.total_min
    FROM combined_with_seg2_duration c
    ORDER BY c.r1_name, c.s1_dep, c.r2_name, c.seg2_duration ASC
  )
  
  -- Résultat final
  SELECT
    d.r1_id::TEXT,
    d.r1_name::TEXT,
    d.r1_long::TEXT,
    d.r1_color::TEXT,
    d.r1_text::TEXT,
    d.s1_dep::TEXT,
    d.s1_arr::TEXT,
    GREATEST(1, EXTRACT(EPOCH FROM (d.s1_arr::TIME - d.s1_dep::TIME))/60)::INTEGER,
    d.r1_headsign::TEXT,
    d.xfer_stop::TEXT,
    d.xfer_name::TEXT,
    d.xfer_city::TEXT,
    d.r2_id::TEXT,
    d.r2_name::TEXT,
    d.r2_long::TEXT,
    d.r2_color::TEXT,
    d.r2_text::TEXT,
    d.s2_dep::TEXT,
    d.s2_arr::TEXT,
    GREATEST(1, EXTRACT(EPOCH FROM (d.s2_arr::TIME - d.s2_dep::TIME))/60)::INTEGER,
    d.r2_headsign::TEXT,
    GREATEST(1, d.wait_min)::INTEGER,
    GREATEST(1, d.total_min)::INTEGER
  FROM deduplicated d
  ORDER BY d.s1_dep, d.total_min, d.r1_name, d.r2_name
  LIMIT 300;
  
END;
$$ LANGUAGE plpgsql;
