-- Plan interactif réseau (lignes de bus) — fonctions copiées depuis bus-connect.
-- Sources :
--   sql/get_network_map_data.sql
--   sql/get_stop_route_mapping.sql
--   supabase/migrations/20240124_create_plan_interactif_function_fixed.sql
--   supabase/migrations/20260404_create_optimized_shapes_function.sql
--   supabase/migrations/20260404_create_shapes_cache_table.sql

-- ============================================================================
-- Index (bus-connect 20240124 + 20260404)
-- ============================================================================

CREATE INDEX IF NOT EXISTS idx_trips_network_route
ON public.trips (network_id, route_id);

CREATE INDEX IF NOT EXISTS idx_trips_network_route_shape
ON public.trips (network_id, route_id, shape_id);

CREATE INDEX IF NOT EXISTS idx_trips_network_route_direction_shape
ON public.trips (network_id, route_id, direction_id, shape_id)
WHERE shape_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_stop_times_network_trip
ON public.stop_times (network_id, trip_id);

CREATE INDEX IF NOT EXISTS idx_stops_network_coords
ON public.stops (network_id, stop_lat, stop_lon)
WHERE stop_lat IS NOT NULL AND stop_lon IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_shapes_network_id_sequence
ON public.shapes (network_id, shape_id, shape_pt_sequence);

CREATE INDEX IF NOT EXISTS idx_routes_network_route_id
ON public.routes (network_id, route_id);

-- ============================================================================
-- get_network_map_data (bus-connect sql/get_network_map_data.sql)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_network_map_data(p_network_id TEXT)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
    result JSON;
BEGIN
    SELECT json_build_object(
        'routes', (
            SELECT COALESCE(json_agg(json_build_object(
                'route_id', r.route_id,
                'route_short_name', r.route_short_name,
                'route_long_name', r.route_long_name,
                'route_color', r.route_color,
                'route_text_color', r.route_text_color,
                'route_type', r.route_type
            )), '[]'::json)
            FROM routes r
            WHERE r.network_id = p_network_id
              AND (r.etat IS NULL OR r.etat = 1)
        ),
        'stops', (
            SELECT COALESCE(json_agg(json_build_object(
                'stop_id', s.stop_id,
                'stop_name', s.stop_name,
                'stop_lat', s.stop_lat,
                'stop_lon', s.stop_lon
            )), '[]'::json)
            FROM stops s
            WHERE s.network_id = p_network_id
              AND s.stop_lat IS NOT NULL
              AND s.stop_lon IS NOT NULL
        ),
        'route_shapes', (
            SELECT COALESCE(json_agg(json_build_object(
                'route_id', rs.route_id,
                'shape_ids', rs.shape_ids
            )), '[]'::json)
            FROM (
                SELECT
                    t.route_id,
                    json_agg(DISTINCT t.shape_id) AS shape_ids
                FROM trips t
                WHERE t.network_id = p_network_id
                  AND t.shape_id IS NOT NULL
                GROUP BY t.route_id
            ) rs
        ),
        'shapes', (
            SELECT COALESCE(json_object_agg(
                shape_id,
                coordinates
            ), '{}'::json)
            FROM (
                SELECT
                    shape_id,
                    json_agg(
                        json_build_array(shape_pt_lon, shape_pt_lat)
                        ORDER BY shape_pt_sequence
                    ) AS coordinates
                FROM shapes
                WHERE network_id = p_network_id
                GROUP BY shape_id
            ) grouped_shapes
        )
    ) INTO result;

    RETURN result;
END;
$$;

-- ============================================================================
-- get_stop_route_mapping (bus-connect sql/get_stop_route_mapping.sql)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_stop_route_mapping(p_network_id TEXT)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
    RETURN (
        SELECT COALESCE(json_object_agg(stop_id, route_ids), '{}'::json)
        FROM (
            SELECT
                st.stop_id,
                json_agg(DISTINCT t.route_id) AS route_ids
            FROM stop_times st
            JOIN trips t ON t.trip_id = st.trip_id AND t.network_id = st.network_id
            WHERE st.network_id = p_network_id
            GROUP BY st.stop_id
        ) mapping
    );
END;
$$;

-- ============================================================================
-- plan_interactif_stops / plan_interactif_shapes (bus-connect 20240124)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.plan_interactif_stops(
  p_network_id TEXT,
  p_route_ids TEXT[]
)
RETURNS TABLE (
  stop_id TEXT,
  stop_name TEXT,
  stop_lat NUMERIC,
  stop_lon NUMERIC,
  stop_desc TEXT,
  route_ids TEXT[]
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  RETURN QUERY
  WITH
  selected_trips AS (
    SELECT DISTINCT t.trip_id, t.route_id
    FROM trips t
    WHERE t.network_id = p_network_id
      AND t.route_id = ANY(p_route_ids)
  ),
  stops_with_routes AS (
    SELECT DISTINCT
      s.stop_id,
      s.stop_name,
      s.stop_lat,
      s.stop_lon,
      s.stop_desc,
      t.route_id
    FROM stop_times st
    INNER JOIN stops s ON s.stop_id = st.stop_id AND s.network_id = st.network_id
    INNER JOIN selected_trips t ON t.trip_id = st.trip_id
    WHERE st.network_id = p_network_id
      AND s.stop_lat IS NOT NULL
      AND s.stop_lon IS NOT NULL
  )
  SELECT
    swr.stop_id,
    swr.stop_name,
    swr.stop_lat,
    swr.stop_lon,
    swr.stop_desc,
    array_agg(DISTINCT swr.route_id ORDER BY swr.route_id) AS route_ids
  FROM stops_with_routes swr
  GROUP BY
    swr.stop_id,
    swr.stop_name,
    swr.stop_lat,
    swr.stop_lon,
    swr.stop_desc
  ORDER BY swr.stop_name;
END;
$$;

CREATE OR REPLACE FUNCTION public.plan_interactif_shapes(
  p_network_id TEXT,
  p_route_ids TEXT[]
)
RETURNS TABLE (
  route_id TEXT,
  route_short_name TEXT,
  route_long_name TEXT,
  route_color TEXT,
  route_text_color TEXT,
  coordinates JSONB
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  RETURN QUERY
  WITH
  route_shapes AS (
    SELECT DISTINCT
      t.route_id,
      t.shape_id
    FROM trips t
    WHERE t.network_id = p_network_id
      AND t.route_id = ANY(p_route_ids)
      AND t.shape_id IS NOT NULL
  ),
  shape_coordinates AS (
    SELECT
      rs.route_id,
      rs.shape_id,
      jsonb_agg(
        jsonb_build_array(s.shape_pt_lon, s.shape_pt_lat)
        ORDER BY s.shape_pt_sequence
      ) AS shape_coords
    FROM route_shapes rs
    INNER JOIN shapes s ON s.shape_id = rs.shape_id AND s.network_id = p_network_id
    WHERE s.shape_pt_lon IS NOT NULL
      AND s.shape_pt_lat IS NOT NULL
    GROUP BY rs.route_id, rs.shape_id
  ),
  route_coordinates AS (
    SELECT
      sc.route_id,
      jsonb_agg(sc.shape_coords ORDER BY sc.shape_id) AS coordinates
    FROM shape_coordinates sc
    GROUP BY sc.route_id
  )
  SELECT
    r.route_id,
    r.route_short_name,
    r.route_long_name,
    r.route_color,
    r.route_text_color,
    COALESCE(rc.coordinates, '[]'::jsonb) AS coordinates
  FROM routes r
  LEFT JOIN route_coordinates rc ON rc.route_id = r.route_id
  WHERE r.network_id = p_network_id
    AND r.route_id = ANY(p_route_ids)
  ORDER BY r.route_short_name;
END;
$$;

-- ============================================================================
-- plan_interactif_shapes_optimized / simplified (bus-connect 20260404)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.plan_interactif_shapes_optimized(
  p_network_id TEXT,
  p_route_ids TEXT[]
)
RETURNS TABLE (
  route_id TEXT,
  route_short_name TEXT,
  route_long_name TEXT,
  route_color TEXT,
  route_text_color TEXT,
  coordinates JSONB
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  RETURN QUERY
  WITH
  unique_shapes AS (
    SELECT DISTINCT
      t.route_id,
      t.shape_id
    FROM trips t
    WHERE t.network_id = p_network_id
      AND t.route_id = ANY(p_route_ids)
      AND t.shape_id IS NOT NULL
  ),
  shape_points AS (
    SELECT
      us.route_id,
      us.shape_id,
      s.shape_pt_lon,
      s.shape_pt_lat,
      s.shape_pt_sequence
    FROM unique_shapes us
    INNER JOIN shapes s ON s.shape_id = us.shape_id AND s.network_id = p_network_id
    WHERE s.shape_pt_lon IS NOT NULL
      AND s.shape_pt_lat IS NOT NULL
  ),
  shape_coordinates AS (
    SELECT
      sp.route_id,
      sp.shape_id,
      jsonb_agg(
        jsonb_build_array(sp.shape_pt_lon, sp.shape_pt_lat)
        ORDER BY sp.shape_pt_sequence
      ) AS shape_coords
    FROM shape_points sp
    GROUP BY sp.route_id, sp.shape_id
  ),
  route_coordinates AS (
    SELECT
      sc.route_id,
      jsonb_agg(sc.shape_coords ORDER BY sc.shape_id) AS coordinates
    FROM shape_coordinates sc
    GROUP BY sc.route_id
  )
  SELECT
    r.route_id,
    r.route_short_name,
    r.route_long_name,
    r.route_color,
    r.route_text_color,
    COALESCE(rc.coordinates, '[]'::jsonb) AS coordinates
  FROM routes r
  LEFT JOIN route_coordinates rc ON rc.route_id = r.route_id
  WHERE r.network_id = p_network_id
    AND r.route_id = ANY(p_route_ids)
  ORDER BY r.route_short_name;
END;
$$;

CREATE OR REPLACE FUNCTION public.plan_interactif_shapes_simplified(
  p_network_id TEXT,
  p_route_ids TEXT[],
  p_simplify_factor INTEGER DEFAULT 5
)
RETURNS TABLE (
  route_id TEXT,
  route_short_name TEXT,
  route_long_name TEXT,
  route_color TEXT,
  route_text_color TEXT,
  coordinates JSONB
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  RETURN QUERY
  WITH
  unique_shapes AS (
    SELECT DISTINCT
      t.route_id,
      t.shape_id
    FROM trips t
    WHERE t.network_id = p_network_id
      AND t.route_id = ANY(p_route_ids)
      AND t.shape_id IS NOT NULL
  ),
  shape_points_numbered AS (
    SELECT
      us.route_id,
      us.shape_id,
      s.shape_pt_lon,
      s.shape_pt_lat,
      s.shape_pt_sequence,
      ROW_NUMBER() OVER (PARTITION BY us.route_id, us.shape_id ORDER BY s.shape_pt_sequence) AS rn,
      COUNT(*) OVER (PARTITION BY us.route_id, us.shape_id) AS total_points
    FROM unique_shapes us
    INNER JOIN shapes s ON s.shape_id = us.shape_id AND s.network_id = p_network_id
    WHERE s.shape_pt_lon IS NOT NULL
      AND s.shape_pt_lat IS NOT NULL
  ),
  shape_points_filtered AS (
    SELECT
      route_id,
      shape_id,
      shape_pt_lon,
      shape_pt_lat,
      shape_pt_sequence
    FROM shape_points_numbered
    WHERE rn = 1
       OR rn = total_points
       OR (rn % p_simplify_factor) = 0
  ),
  shape_coordinates AS (
    SELECT
      sp.route_id,
      sp.shape_id,
      jsonb_agg(
        jsonb_build_array(sp.shape_pt_lon, sp.shape_pt_lat)
        ORDER BY sp.shape_pt_sequence
      ) AS shape_coords
    FROM shape_points_filtered sp
    GROUP BY sp.route_id, sp.shape_id
  ),
  route_coordinates AS (
    SELECT
      sc.route_id,
      jsonb_agg(sc.shape_coords ORDER BY sc.shape_id) AS coordinates
    FROM shape_coordinates sc
    GROUP BY sc.route_id
  )
  SELECT
    r.route_id,
    r.route_short_name,
    r.route_long_name,
    r.route_color,
    r.route_text_color,
    COALESCE(rc.coordinates, '[]'::jsonb) AS coordinates
  FROM routes r
  LEFT JOIN route_coordinates rc ON rc.route_id = r.route_id
  WHERE r.network_id = p_network_id
    AND r.route_id = ANY(p_route_ids)
  ORDER BY r.route_short_name;
END;
$$;

-- ============================================================================
-- route_shapes_cache (bus-connect 20260404)
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.route_shapes_cache (
  network_id TEXT NOT NULL,
  route_id TEXT NOT NULL,
  route_short_name TEXT,
  route_long_name TEXT,
  route_color TEXT,
  route_text_color TEXT,
  coordinates JSONB NOT NULL DEFAULT '[]'::jsonb,
  shape_count INTEGER DEFAULT 0,
  point_count INTEGER DEFAULT 0,
  updated_at TIMESTAMPTZ DEFAULT NOW(),
  PRIMARY KEY (network_id, route_id)
);

CREATE INDEX IF NOT EXISTS idx_route_shapes_cache_network
ON public.route_shapes_cache (network_id);

CREATE OR REPLACE FUNCTION public.plan_interactif_shapes_cached(
  p_network_id TEXT,
  p_route_ids TEXT[]
)
RETURNS TABLE (
  route_id TEXT,
  route_short_name TEXT,
  route_long_name TEXT,
  route_color TEXT,
  route_text_color TEXT,
  coordinates JSONB
)
LANGUAGE sql
STABLE
SECURITY DEFINER
AS $$
  SELECT
    rsc.route_id,
    rsc.route_short_name,
    rsc.route_long_name,
    rsc.route_color,
    rsc.route_text_color,
    rsc.coordinates
  FROM route_shapes_cache rsc
  WHERE rsc.network_id = p_network_id
    AND rsc.route_id = ANY(p_route_ids)
  ORDER BY rsc.route_short_name;
$$;

CREATE OR REPLACE FUNCTION public.refresh_route_shapes_cache(
  p_network_id TEXT
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_count INTEGER := 0;
BEGIN
  DELETE FROM route_shapes_cache WHERE network_id = p_network_id;

  INSERT INTO route_shapes_cache (
    network_id, route_id, route_short_name, route_long_name,
    route_color, route_text_color, coordinates, shape_count, point_count
  )
  WITH
  unique_shapes AS (
    SELECT DISTINCT
      t.route_id,
      t.shape_id
    FROM trips t
    WHERE t.network_id = p_network_id
      AND t.shape_id IS NOT NULL
  ),
  shape_coordinates AS (
    SELECT
      us.route_id,
      us.shape_id,
      jsonb_agg(
        jsonb_build_array(s.shape_pt_lon, s.shape_pt_lat)
        ORDER BY s.shape_pt_sequence
      ) AS shape_coords,
      COUNT(*) AS point_count
    FROM unique_shapes us
    INNER JOIN shapes s ON s.shape_id = us.shape_id AND s.network_id = p_network_id
    WHERE s.shape_pt_lon IS NOT NULL
      AND s.shape_pt_lat IS NOT NULL
    GROUP BY us.route_id, us.shape_id
  ),
  route_coordinates AS (
    SELECT
      sc.route_id,
      jsonb_agg(sc.shape_coords ORDER BY sc.shape_id) AS coordinates,
      COUNT(*) AS shape_count,
      SUM(sc.point_count) AS total_points
    FROM shape_coordinates sc
    GROUP BY sc.route_id
  )
  SELECT
    p_network_id,
    r.route_id,
    r.route_short_name,
    r.route_long_name,
    r.route_color,
    r.route_text_color,
    COALESCE(rc.coordinates, '[]'::jsonb),
    COALESCE(rc.shape_count, 0)::INTEGER,
    COALESCE(rc.total_points, 0)::INTEGER
  FROM routes r
  LEFT JOIN route_coordinates rc ON rc.route_id = r.route_id
  WHERE r.network_id = p_network_id;

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

CREATE OR REPLACE FUNCTION public.refresh_all_route_shapes_cache()
RETURNS TABLE (network_id TEXT, routes_count INTEGER)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_network RECORD;
  v_count INTEGER;
BEGIN
  FOR v_network IN SELECT DISTINCT r.network_id FROM routes r LOOP
    v_count := refresh_route_shapes_cache(v_network.network_id);
    network_id := v_network.network_id;
    routes_count := v_count;
    RETURN NEXT;
  END LOOP;
END;
$$;

-- ============================================================================
-- get_route_all_shapes (utilisé par Horaires/map.js + TUM iOS)
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_route_all_shapes(
  p_network_id TEXT,
  p_route_id TEXT
)
RETURNS TABLE (
  shape_id TEXT,
  coordinates JSONB
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
BEGIN
  RETURN QUERY
  WITH unique_shapes AS (
    SELECT DISTINCT t.shape_id
    FROM trips t
    WHERE t.network_id = p_network_id
      AND t.route_id = p_route_id
      AND t.shape_id IS NOT NULL
  )
  SELECT
    us.shape_id,
    jsonb_agg(
      jsonb_build_array(s.shape_pt_lon, s.shape_pt_lat)
      ORDER BY s.shape_pt_sequence
    ) AS coordinates
  FROM unique_shapes us
  INNER JOIN shapes s ON s.shape_id = us.shape_id AND s.network_id = p_network_id
  WHERE s.shape_pt_lon IS NOT NULL
    AND s.shape_pt_lat IS NOT NULL
  GROUP BY us.shape_id
  ORDER BY us.shape_id;
END;
$$;

-- ============================================================================
-- Permissions
-- ============================================================================

GRANT EXECUTE ON FUNCTION public.get_network_map_data(TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_stop_route_mapping(TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.plan_interactif_stops(TEXT, TEXT[]) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.plan_interactif_shapes(TEXT, TEXT[]) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.plan_interactif_shapes_optimized(TEXT, TEXT[]) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.plan_interactif_shapes_simplified(TEXT, TEXT[], INTEGER) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.plan_interactif_shapes_cached(TEXT, TEXT[]) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.refresh_route_shapes_cache(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.refresh_all_route_shapes_cache() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_route_all_shapes(TEXT, TEXT) TO anon, authenticated;

GRANT SELECT ON public.route_shapes_cache TO anon, authenticated;

ALTER TABLE public.route_shapes_cache ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Allow read access to route_shapes_cache" ON public.route_shapes_cache;
CREATE POLICY "Allow read access to route_shapes_cache" ON public.route_shapes_cache
  FOR SELECT USING (true);

COMMENT ON FUNCTION public.get_network_map_data IS 'Données plan interactif par réseau (bus-connect LineList/InteractiveMap)';
COMMENT ON FUNCTION public.get_stop_route_mapping IS 'Mapping arrêt → lignes (bus-connect)';
COMMENT ON FUNCTION public.plan_interactif_shapes_cached IS 'Tracés depuis cache précalculé (bus-connect Horaires/map.js)';
COMMENT ON FUNCTION public.get_route_all_shapes IS 'Tous les tracés GTFS d''une ligne (bus-connect Horaires/map.js)';
