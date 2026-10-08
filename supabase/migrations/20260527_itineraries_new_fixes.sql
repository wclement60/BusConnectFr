-- ============================================================================
-- Correctifs sur la voie "new" :
--   1. Extension unaccent + RPC `search_stops_new` (recherche insensible accents)
--   2. Découpage `find_itineraries_new` en 2 RPCs distinctes :
--        - find_itineraries_new        : direct + 1 correspondance (rapide)
--        - find_2t_itineraries_new     : 2 correspondances (optionnelle)
--      Cela évite qu'une recherche 2-corresp. lourde fasse timeout l'ensemble
--      (erreur 57014 : "canceling statement due to statement timeout").
--      Les deux RPC sont appelées en parallèle côté client ; si la 2-corresp.
--      échoue, l'utilisateur garde quand même les direct + 1 corresp.
--   3. statement_timeout étendu sur la fonction lourde.
-- ============================================================================

-- Tente d'installer unaccent dans `extensions` puis `public` (sans bloquer si déjà
-- installé ailleurs ou indisponible).
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'unaccent') THEN
    BEGIN
      EXECUTE 'CREATE EXTENSION unaccent WITH SCHEMA extensions';
    EXCEPTION WHEN OTHERS THEN
      BEGIN
        EXECUTE 'CREATE EXTENSION unaccent WITH SCHEMA public';
      EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'unaccent extension not available, falling back to LOWER-only search';
      END;
    END;
  END IF;
END $$;

-- Wrapper qui trouve `unaccent` peu importe son schéma. On force la search_path
-- pour qu'EXECUTE résolve la fonction dans `public`, `extensions` ou
-- `pg_catalog`. Si rien n'est trouvé, on retourne la chaîne d'entrée (la
-- recherche redevient juste sensible aux accents, sans planter).
CREATE OR REPLACE FUNCTION public.unaccent_safe(input TEXT)
RETURNS TEXT
LANGUAGE plpgsql
STABLE
SET search_path TO public, extensions, pg_catalog
AS $$
DECLARE
  result TEXT;
BEGIN
  IF input IS NULL THEN RETURN NULL; END IF;
  BEGIN
    EXECUTE 'SELECT unaccent($1)' INTO result USING input;
    RETURN result;
  EXCEPTION WHEN OTHERS THEN
    RETURN input;
  END;
END;
$$;

GRANT EXECUTE ON FUNCTION public.unaccent_safe(TEXT) TO anon, authenticated, service_role;

-- ----------------------------------------------------------------------------
-- search_stops_new : recherche d'arrêts insensible aux accents et à la casse
-- ----------------------------------------------------------------------------

DROP FUNCTION IF EXISTS search_stops_new(TEXT, TEXT, INTEGER);

CREATE OR REPLACE FUNCTION search_stops_new(
  p_network_id TEXT,
  p_query TEXT,
  p_limit INTEGER DEFAULT 30
)
RETURNS TABLE (
  stop_id TEXT,
  stop_name TEXT,
  -- Les colonnes stops.stop_lat / stop_lon sont en numeric(9,6) ; on les cast en
  -- DOUBLE PRECISION pour que le décodeur JSON Swift voie bien des nombres flottants.
  stop_lat DOUBLE PRECISION,
  stop_lon DOUBLE PRECISION,
  city TEXT,
  network_id TEXT
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
  needle TEXT;
  pattern TEXT;
BEGIN
  IF p_query IS NULL OR length(trim(p_query)) < 2 THEN
    RETURN;
  END IF;

  needle := lower(public.unaccent_safe(trim(p_query)));
  pattern := '%' || needle || '%';

  RETURN QUERY
  SELECT
    s.stop_id::TEXT,
    s.stop_name::TEXT,
    s.stop_lat::DOUBLE PRECISION,
    s.stop_lon::DOUBLE PRECISION,
    s.city::TEXT,
    s.network_id::TEXT
  FROM stops s
  WHERE s.network_id = p_network_id
    AND lower(public.unaccent_safe(s.stop_name)) LIKE pattern
  ORDER BY
    -- Les arrêts qui commencent par le terme remontent
    CASE WHEN lower(public.unaccent_safe(s.stop_name)) LIKE (needle || '%') THEN 0 ELSE 1 END,
    s.stop_name
  LIMIT p_limit;
END;
$$;

GRANT EXECUTE ON FUNCTION search_stops_new(TEXT, TEXT, INTEGER)
  TO anon, authenticated, service_role;

-- ----------------------------------------------------------------------------
-- find_itineraries_new : DIRECT + 1 CORRESPONDANCE uniquement
-- ----------------------------------------------------------------------------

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
  valid_services AS (
    SELECT c.service_id
    FROM calendar c
    WHERE c.network_id = p_network_id
      AND c.start_date <= p_date::date
      AND c.end_date >= p_date::date
      AND CASE p_day_of_week::integer
        WHEN 0 THEN c.sunday  WHEN 1 THEN c.monday   WHEN 2 THEN c.tuesday
        WHEN 3 THEN c.wednesday WHEN 4 THEN c.thursday WHEN 5 THEN c.friday
        WHEN 6 THEN c.saturday ELSE false
      END IS TRUE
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

  -- Segment 1 : tous les tronçons partant d'un arrêt d'origine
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
    JOIN stops s2 ON st2.stop_id = s2.stop_id AND s2.network_id = p_network_id
    WHERE st1.stop_id = ANY(p_origin_stop_ids)
      AND (p_time IS NULL OR p_time = '' OR st1.departure_time >= p_time)
  ),

  -- Direct : arrivée dans la destination
  direct_dedup AS (
    SELECT DISTINCT ON (s.route_short_name, s.dep_time, s.arr_time)
      s.route_id, s.route_short_name, s.route_color, s.route_text_color,
      s.trip_headsign, s.dep_time, s.arr_time,
      GREATEST(1, EXTRACT(EPOCH FROM (s.arr_time::TIME - s.dep_time::TIME))/60)::INTEGER AS duration_min
    FROM seg1_all s
    WHERE s.to_stop_id = ANY(p_destination_stop_ids)
      AND s.arr_time::TIME > s.dep_time::TIME
    ORDER BY s.route_short_name, s.dep_time, s.arr_time, s.trip_id
  ),

  direct_top AS (
    SELECT * FROM direct_dedup
    ORDER BY dep_time, duration_min
    LIMIT 30
  ),

  -- Segment final : tronçons arrivant à la destination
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
    WHERE st2.stop_id = ANY(p_destination_stop_ids)
      AND st1.stop_id != ALL(p_origin_stop_ids)
      AND st1.stop_id != ALL(p_destination_stop_ids)
  ),

  seg1_for_transfer AS (
    SELECT * FROM seg1_all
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

-- ----------------------------------------------------------------------------
-- find_2t_itineraries_new : 2 correspondances uniquement
-- Optimisations majeures :
--   - on PRÉ-FILTRE les trips qui touchent à la fois un hub1 ET un hub2 avant
--     de générer toutes les paires de stop_times (réduction massive de seg_mid)
--   - statement_timeout étendu à 120s pour les gros réseaux
-- ----------------------------------------------------------------------------

DROP FUNCTION IF EXISTS find_2t_itineraries_new(TEXT, TEXT[], TEXT[], TEXT, TEXT, TEXT, INTEGER);

CREATE OR REPLACE FUNCTION find_2t_itineraries_new(
  p_network_id TEXT,
  p_origin_stop_ids TEXT[],
  p_destination_stop_ids TEXT[],
  p_date TEXT,
  p_time TEXT,
  p_day_of_week TEXT,
  p_max_results INTEGER DEFAULT 20
)
RETURNS TABLE (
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
  seg2_headsign TEXT,

  transfer2_stop_id TEXT,
  transfer2_stop_name TEXT,
  transfer2_stop_city TEXT,
  wait2 INTEGER,

  seg3_route_id TEXT,
  seg3_route_name TEXT,
  seg3_route_color TEXT,
  seg3_route_text_color TEXT,
  seg3_departure_time TEXT,
  seg3_arrival_time TEXT,
  seg3_duration INTEGER,
  seg3_headsign TEXT
)
LANGUAGE plpgsql
SET statement_timeout TO '120s'
AS $$
BEGIN
  RETURN QUERY
  WITH
  valid_services AS (
    SELECT c.service_id
    FROM calendar c
    WHERE c.network_id = p_network_id
      AND c.start_date <= p_date::date
      AND c.end_date >= p_date::date
      AND CASE p_day_of_week::integer
        WHEN 0 THEN c.sunday  WHEN 1 THEN c.monday   WHEN 2 THEN c.tuesday
        WHEN 3 THEN c.wednesday WHEN 4 THEN c.thursday WHEN 5 THEN c.friday
        WHEN 6 THEN c.saturday ELSE false
      END IS TRUE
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

  seg1 AS (
    SELECT DISTINCT
      r.route_short_name,
      r.route_color,
      r.route_text_color,
      vt.route_id,
      vt.trip_headsign,
      st1.departure_time,
      st2.stop_id           AS xfer1_id,
      s2.stop_name          AS xfer1_name,
      COALESCE(s2.city,'')  AS xfer1_city,
      st2.arrival_time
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

  seg3 AS (
    SELECT DISTINCT
      r.route_short_name,
      r.route_color,
      r.route_text_color,
      vt.route_id,
      vt.trip_headsign,
      st1.stop_id           AS xfer2_id,
      s1.stop_name          AS xfer2_name,
      COALESCE(s1.city,'')  AS xfer2_city,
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

  hub1_stops AS (
    SELECT DISTINCT xfer1_name AS name, xfer1_city AS city FROM seg1
  ),
  hub2_stops AS (
    SELECT DISTINCT xfer2_name AS name, xfer2_city AS city FROM seg3
  ),

  -- OPTIMISATION : pré-filtre les trips qui touchent à la fois un hub1 ET un hub2
  -- Sans ça, seg_mid devient O(trips * stops^2) sur tout le réseau.
  trips_touching_hub1 AS (
    SELECT DISTINCT vt.trip_id
    FROM valid_trips vt
    JOIN stop_times st ON vt.trip_id = st.trip_id
    JOIN stops s ON st.stop_id = s.stop_id AND s.network_id = p_network_id
    JOIN hub1_stops h1 ON s.stop_name = h1.name AND COALESCE(s.city,'') = h1.city
  ),
  trips_touching_hub2 AS (
    SELECT DISTINCT vt.trip_id
    FROM valid_trips vt
    JOIN stop_times st ON vt.trip_id = st.trip_id
    JOIN stops s ON st.stop_id = s.stop_id AND s.network_id = p_network_id
    JOIN hub2_stops h2 ON s.stop_name = h2.name AND COALESCE(s.city,'') = h2.city
  ),
  bridge_trips AS (
    SELECT vt.trip_id, vt.route_id, vt.trip_headsign, r.route_short_name, r.route_color, r.route_text_color
    FROM valid_trips vt
    JOIN routes r ON vt.route_id = r.route_id AND r.network_id = p_network_id
    WHERE vt.trip_id IN (SELECT trip_id FROM trips_touching_hub1)
      AND vt.trip_id IN (SELECT trip_id FROM trips_touching_hub2)
  ),

  seg_mid AS (
    SELECT DISTINCT
      bt.route_short_name,
      bt.route_color,
      bt.route_text_color,
      bt.route_id,
      bt.trip_headsign,
      s1.stop_name          AS from_stop,
      COALESCE(s1.city,'')  AS from_city,
      st1.departure_time,
      s2.stop_name          AS to_stop,
      COALESCE(s2.city,'')  AS to_city,
      st2.arrival_time
    FROM bridge_trips bt
    JOIN stop_times st1 ON bt.trip_id = st1.trip_id
    JOIN stop_times st2 ON bt.trip_id = st2.trip_id AND st2.stop_sequence > st1.stop_sequence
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

  -- Routes qui passent par un hub1 et peuvent atteindre un arrêt donné
  -- => permet d'éliminer les correspondances inutiles
  route_from_hub1_reachable AS (
    SELECT DISTINCT
      r.route_short_name,
      s1.stop_name          AS from_hub,
      COALESCE(s1.city,'')  AS from_city,
      s2.stop_name          AS to_stop,
      COALESCE(s2.city,'')  AS to_city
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

  combined AS (
    SELECT
      s1.route_id          AS r1_id,
      s1.route_short_name  AS r1_name,
      s1.route_color       AS r1_color,
      s1.route_text_color  AS r1_text,
      s1.trip_headsign     AS r1_headsign,
      s1.departure_time    AS s1_dep,
      s1.arrival_time      AS s1_arr,
      s1.xfer1_id,
      s1.xfer1_name,
      s1.xfer1_city,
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
      s3.xfer2_id          AS xfer2_id_real,
      s3.departure_time    AS s3_dep,
      s3.arrival_time      AS s3_arr,
      EXTRACT(EPOCH FROM (s3.arrival_time::TIME - s1.departure_time::TIME))/60 AS total_min,
      EXTRACT(EPOCH FROM (sm.departure_time::TIME - s1.arrival_time::TIME))/60 AS wait1_min,
      EXTRACT(EPOCH FROM (s3.departure_time::TIME - sm.arrival_time::TIME))/60 AS wait2_min
    FROM seg1 s1
    JOIN seg_mid sm     ON s1.xfer1_name = sm.from_stop AND s1.xfer1_city = sm.from_city
    JOIN seg3 s3        ON sm.to_stop = s3.xfer2_name AND sm.to_city = s3.xfer2_city
    WHERE (s1.route_id != sm.route_id OR s1.trip_headsign != sm.trip_headsign)
      AND (sm.route_id != s3.route_id OR sm.trip_headsign != s3.trip_headsign)
      AND sm.departure_time::TIME > s1.arrival_time::TIME
      AND s3.departure_time::TIME > sm.arrival_time::TIME
      AND EXTRACT(EPOCH FROM (sm.departure_time::TIME - s1.arrival_time::TIME))/60 BETWEEN 2 AND 60
      AND EXTRACT(EPOCH FROM (s3.departure_time::TIME - sm.arrival_time::TIME))/60 BETWEEN 2 AND 60
      AND NOT EXISTS (
        SELECT 1 FROM route_from_hub1_reachable rr
        WHERE rr.route_short_name = s1.route_short_name
          AND rr.from_hub  = s1.xfer1_name
          AND rr.from_city = s1.xfer1_city
          AND rr.to_stop   = sm.to_stop
          AND rr.to_city   = sm.to_city
      )
  ),

  dedup AS (
    SELECT DISTINCT ON (c.r1_name, c.s1_dep, c.r2_name, c.r3_name)
      c.*
    FROM combined c
    ORDER BY c.r1_name, c.s1_dep, c.r2_name, c.r3_name, c.total_min ASC
  )

  SELECT
    d.s1_dep::TEXT, d.s3_arr::TEXT, GREATEST(1, d.total_min)::INTEGER,
    d.r1_id::TEXT, d.r1_name::TEXT, d.r1_color::TEXT, d.r1_text::TEXT,
    d.s1_dep::TEXT, d.s1_arr::TEXT,
    GREATEST(1, EXTRACT(EPOCH FROM (d.s1_arr::TIME - d.s1_dep::TIME))/60)::INTEGER,
    d.r1_headsign::TEXT,
    d.xfer1_id::TEXT, d.xfer1_name::TEXT, d.xfer1_city::TEXT,
    GREATEST(1, d.wait1_min)::INTEGER,
    d.r2_id::TEXT, d.r2_name::TEXT, d.r2_color::TEXT, d.r2_text::TEXT,
    d.s2_dep::TEXT, d.s2_arr::TEXT,
    GREATEST(1, EXTRACT(EPOCH FROM (d.s2_arr::TIME - d.s2_dep::TIME))/60)::INTEGER,
    d.r2_headsign::TEXT,
    d.xfer2_id_real::TEXT, d.xfer2_name::TEXT, d.xfer2_city::TEXT,
    GREATEST(1, d.wait2_min)::INTEGER,
    d.r3_id::TEXT, d.r3_name::TEXT, d.r3_color::TEXT, d.r3_text::TEXT,
    d.s3_dep::TEXT, d.s3_arr::TEXT,
    GREATEST(1, EXTRACT(EPOCH FROM (d.s3_arr::TIME - d.s3_dep::TIME))/60)::INTEGER,
    d.r3_headsign::TEXT
  FROM dedup d
  ORDER BY d.s1_dep, d.total_min
  LIMIT p_max_results;
END;
$$;

GRANT EXECUTE ON FUNCTION find_2t_itineraries_new(TEXT, TEXT[], TEXT[], TEXT, TEXT, TEXT, INTEGER)
  TO anon, authenticated, service_role;
