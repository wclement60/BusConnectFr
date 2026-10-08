-- Correction pour les correspondances avec arrêts en face (même nom, même ville, stop_id différent)
-- Exemple: Descendre à MAIRIE (PSMMAI1) et prendre le bus à MAIRIE (PSMMAI2) en face

DROP FUNCTION IF EXISTS find_itineraries_2_transfers(TEXT, TEXT[], TEXT[], TEXT, TEXT, TEXT);

CREATE OR REPLACE FUNCTION find_itineraries_2_transfers(
  p_network_id TEXT,
  p_origin_stop_ids TEXT[],
  p_destination_stop_ids TEXT[],
  p_date TEXT,
  p_time TEXT,
  p_day_of_week TEXT
)
RETURNS TABLE (
  seg1_route_name TEXT,
  seg1_route_color TEXT,
  seg1_departure TEXT,
  seg1_arrival TEXT,
  seg1_headsign TEXT,
  transfer1_stop TEXT,
  transfer1_city TEXT,
  seg2_route_name TEXT,
  seg2_route_color TEXT,
  seg2_departure TEXT,
  seg2_arrival TEXT,
  seg2_headsign TEXT,
  transfer2_stop TEXT,
  transfer2_city TEXT,
  seg3_route_name TEXT,
  seg3_route_color TEXT,
  seg3_departure TEXT,
  seg3_arrival TEXT,
  seg3_headsign TEXT,
  total_duration INTEGER,
  wait1 INTEGER,
  wait2 INTEGER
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

  -- SEGMENT 1: Origine -> Tous les arrêts atteignables (premier hub potentiel)
  -- On stocke nom+ville pour permettre la correspondance avec l'arrêt d'en face
  seg1 AS (
    SELECT DISTINCT
      r.route_short_name,
      r.route_color,
      vt.route_id,
      vt.trip_headsign,
      st1.departure_time,
      st2.arrival_time,
      s2.stop_name AS xfer1_name,
      COALESCE(s2.city, '') AS xfer1_city
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s2 ON st2.stop_id = s2.stop_id AND s2.network_id = p_network_id
    WHERE st1.stop_id = ANY(p_origin_stop_ids)
      AND (p_time IS NULL OR p_time = '' OR st1.departure_time >= p_time)
      AND st2.stop_id != ALL(p_origin_stop_ids)
      AND st2.stop_id != ALL(p_destination_stop_ids)
  ),

  -- SEGMENT 3: Tous les arrêts d'où on peut atteindre la destination (deuxième hub potentiel)
  seg3 AS (
    SELECT DISTINCT
      r.route_short_name,
      r.route_color,
      vt.route_id,
      vt.trip_headsign,
      s1.stop_name AS xfer2_name,
      COALESCE(s1.city, '') AS xfer2_city,
      st1.departure_time,
      st2.arrival_time
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s1 ON st1.stop_id = s1.stop_id AND s1.network_id = p_network_id
    WHERE st2.stop_id = ANY(p_destination_stop_ids)
      AND st1.stop_id != ALL(p_destination_stop_ids)
      AND st1.stop_id != ALL(p_origin_stop_ids)
  ),

  -- Arrêts hub1 (arrêts d'arrivée de seg1 : nom+ville)
  hub1_stops AS (
    SELECT DISTINCT xfer1_name, xfer1_city FROM seg1
  ),
  
  -- Arrêts hub2 (arrêts de départ de seg3 : nom+ville)
  hub2_stops AS (
    SELECT DISTINCT xfer2_name, xfer2_city FROM seg3
  ),

  -- SEGMENT 2: Trajets qui connectent hub1 à hub2
  -- IMPORTANT: On joint par NOM+VILLE, pas par stop_id !
  -- Cela permet de prendre le bus à l'arrêt d'en face (même nom, même ville)
  seg2 AS (
    SELECT DISTINCT
      r.route_short_name,
      r.route_color,
      vt.route_id,
      vt.trip_headsign,
      s1.stop_name AS from_stop,
      COALESCE(s1.city, '') AS from_city,
      st1.departure_time,
      st2.arrival_time,
      s2.stop_name AS to_stop,
      COALESCE(s2.city, '') AS to_city
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s1 ON st1.stop_id = s1.stop_id AND s1.network_id = p_network_id
    JOIN stops s2 ON st2.stop_id = s2.stop_id AND s2.network_id = p_network_id
    -- Doit partir d'un hub1 (par NOM+VILLE, pas stop_id)
    WHERE EXISTS (
      SELECT 1 FROM hub1_stops h1 
      WHERE s1.stop_name = h1.xfer1_name AND COALESCE(s1.city, '') = h1.xfer1_city
    )
    -- Doit arriver à un hub2 (par NOM+VILLE, pas stop_id)
    AND EXISTS (
      SELECT 1 FROM hub2_stops h2 
      WHERE s2.stop_name = h2.xfer2_name AND COALESCE(s2.city, '') = h2.xfer2_city
    )
    AND s1.stop_name != s2.stop_name
  ),

  -- Pour chaque ligne, depuis chaque hub1, quels arrêts peut-on atteindre ?
  -- Cela permet de détecter : "A2 depuis COLLEGE peut aller à GARE"
  -- Donc pas besoin de descendre au COLLEGE pour prendre A1 vers GARE
  route_from_hub1_reachable AS (
    SELECT DISTINCT
      r.route_short_name,
      s1.stop_name AS from_hub,
      COALESCE(s1.city, '') AS from_city,
      s2.stop_name AS to_stop,
      COALESCE(s2.city, '') AS to_city
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    JOIN stop_times st1 ON vt.trip_id = st1.trip_id
    JOIN stop_times st2 ON vt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
    JOIN stops s1 ON st1.stop_id = s1.stop_id AND s1.network_id = p_network_id
    JOIN stops s2 ON st2.stop_id = s2.stop_id AND s2.network_id = p_network_id
    -- On ne s'intéresse qu'aux hub1 (arrêts de correspondance potentiels)
    WHERE EXISTS (
      SELECT 1 FROM hub1_stops h1
      WHERE s1.stop_name = h1.xfer1_name AND COALESCE(s1.city, '') = h1.xfer1_city
    )
  ),

  -- Combinaisons valides
  combined AS (
    SELECT
      s1.route_short_name AS r1_name,
      s1.route_color AS r1_color,
      s1.route_id AS r1_id,
      s1.trip_headsign AS r1_headsign,
      s1.departure_time AS s1_dep,
      s1.arrival_time AS s1_arr,
      s1.xfer1_name,
      s1.xfer1_city,
      s2.route_short_name AS r2_name,
      s2.route_color AS r2_color,
      s2.route_id AS r2_id,
      s2.trip_headsign AS r2_headsign,
      s2.departure_time AS s2_dep,
      s2.arrival_time AS s2_arr,
      s2.to_stop AS xfer2_name,
      s2.to_city AS xfer2_city,
      s3.route_short_name AS r3_name,
      s3.route_color AS r3_color,
      s3.route_id AS r3_id,
      s3.trip_headsign AS r3_headsign,
      s3.departure_time AS s3_dep,
      s3.arrival_time AS s3_arr,
      EXTRACT(EPOCH FROM (s3.arrival_time::TIME - s1.departure_time::TIME))/60 AS total_min,
      EXTRACT(EPOCH FROM (s2.departure_time::TIME - s1.arrival_time::TIME))/60 AS wait1_min,
      EXTRACT(EPOCH FROM (s3.departure_time::TIME - s2.arrival_time::TIME))/60 AS wait2_min
    FROM seg1 s1
    -- seg1 -> seg2 : correspondance par NOM+VILLE (permet arrêt d'en face)
    JOIN seg2 s2 ON s1.xfer1_name = s2.from_stop AND s1.xfer1_city = s2.from_city
    -- seg2 -> seg3 : correspondance par NOM+VILLE (permet arrêt d'en face)
    JOIN seg3 s3 ON s2.to_stop = s3.xfer2_name AND s2.to_city = s3.xfer2_city
    -- Les lignes doivent être différentes OU même ligne mais direction différente (demi-tour au terminus)
    -- Ex: A1 vers COLLEGE puis A1 vers GARE (même ligne, directions opposées)
    WHERE (s1.route_id != s2.route_id OR s1.trip_headsign != s2.trip_headsign)
      AND (s2.route_id != s3.route_id OR s2.trip_headsign != s3.trip_headsign)
      -- Contraintes horaires
      AND s2.departure_time::TIME > s1.arrival_time::TIME
      AND s3.departure_time::TIME > s2.arrival_time::TIME
      -- Temps d'attente raisonnable (entre 2 et 60 min) - 2 min pour traverser la rue
      AND EXTRACT(EPOCH FROM (s2.departure_time::TIME - s1.arrival_time::TIME))/60 BETWEEN 2 AND 60
      AND EXTRACT(EPOCH FROM (s3.departure_time::TIME - s2.arrival_time::TIME))/60 BETWEEN 2 AND 60
      -- IMPORTANT: Éviter les correspondances INUTILES !
      -- Si la ligne du segment 1 peut atteindre le hub2 DEPUIS le hub1,
      -- alors le segment 2 est inutile - on pourrait rester dans le même bus
      -- Ex: A2 depuis COLLEGE peut aller à GARE, pas besoin de prendre A1
      AND NOT EXISTS (
        SELECT 1 FROM route_from_hub1_reachable rr
        WHERE rr.route_short_name = s1.route_short_name
          AND rr.from_hub = s1.xfer1_name
          AND rr.from_city = s1.xfer1_city
          AND rr.to_stop = s2.to_stop
          AND rr.to_city = s2.to_city
      )
  ),

  -- Dédupliquer : pour chaque combinaison (lignes + heure départ seg1), garder le trajet le plus rapide
  deduplicated AS (
    SELECT DISTINCT ON (c.r1_name, c.s1_dep, c.r2_name, c.r3_name)
      c.*
    FROM combined c
    ORDER BY c.r1_name, c.s1_dep, c.r2_name, c.r3_name, c.total_min ASC
  )

  SELECT
    d.r1_name,
    d.r1_color,
    d.s1_dep::TEXT,
    d.s1_arr::TEXT,
    d.r1_headsign,
    d.xfer1_name,
    d.xfer1_city,
    d.r2_name,
    d.r2_color,
    d.s2_dep::TEXT,
    d.s2_arr::TEXT,
    d.r2_headsign,
    d.xfer2_name,
    d.xfer2_city,
    d.r3_name,
    d.r3_color,
    d.s3_dep::TEXT,
    d.s3_arr::TEXT,
    d.r3_headsign,
    GREATEST(1, d.total_min)::INTEGER,
    GREATEST(1, d.wait1_min)::INTEGER,
    GREATEST(1, d.wait2_min)::INTEGER
  FROM deduplicated d
  ORDER BY d.s1_dep, d.total_min
  LIMIT 100;

END;
$$ LANGUAGE plpgsql;
