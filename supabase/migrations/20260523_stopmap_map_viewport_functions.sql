-- Lightweight RPCs for the interactive plan map (TUM iOS).
-- Avoids loading every stop per network on the client.

-- Index for bbox queries across all networks (logos + viewport stops).
CREATE INDEX IF NOT EXISTS idx_stops_lat_lon_bbox
ON public.stops (stop_lat, stop_lon)
WHERE stop_lat IS NOT NULL AND stop_lon IS NOT NULL;

-- One row per network: centroid + stop count (for network logos at low zoom).
CREATE OR REPLACE FUNCTION public.stopmap_get_network_summaries()
RETURNS TABLE (
  network_id TEXT,
  stop_count BIGINT,
  centroid_lat NUMERIC,
  centroid_lon NUMERIC
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    s.network_id,
    COUNT(*)::BIGINT AS stop_count,
    AVG(s.stop_lat) AS centroid_lat,
    AVG(s.stop_lon) AS centroid_lon
  FROM stops s
  WHERE s.stop_lat IS NOT NULL
    AND s.stop_lon IS NOT NULL
  GROUP BY s.network_id
  ORDER BY s.network_id;
$$;

-- Stops visible in the current map viewport (bbox), capped server-side.
CREATE OR REPLACE FUNCTION public.stopmap_get_stops_in_bbox(
  p_min_lat NUMERIC,
  p_max_lat NUMERIC,
  p_min_lon NUMERIC,
  p_max_lon NUMERIC,
  p_limit INT DEFAULT 1200
)
RETURNS TABLE (
  stop_id TEXT,
  network_id TEXT,
  stop_name TEXT,
  stop_lat NUMERIC,
  stop_lon NUMERIC
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    s.stop_id,
    s.network_id,
    s.stop_name,
    s.stop_lat,
    s.stop_lon
  FROM stops s
  WHERE s.stop_lat IS NOT NULL
    AND s.stop_lon IS NOT NULL
    AND s.stop_lat >= p_min_lat
    AND s.stop_lat <= p_max_lat
    AND s.stop_lon >= p_min_lon
    AND s.stop_lon <= p_max_lon
  ORDER BY s.network_id, s.stop_name
  LIMIT LEAST(GREATEST(COALESCE(p_limit, 1200), 1), 2500);
$$;

GRANT EXECUTE ON FUNCTION public.stopmap_get_network_summaries() TO authenticated, anon;
GRANT EXECUTE ON FUNCTION public.stopmap_get_stops_in_bbox(NUMERIC, NUMERIC, NUMERIC, NUMERIC, INT) TO authenticated, anon;

COMMENT ON FUNCTION public.stopmap_get_network_summaries IS 'Centroïdes et effectifs par réseau pour les logos carte (plan interactif TUM)';
COMMENT ON FUNCTION public.stopmap_get_stops_in_bbox IS 'Arrêts dans une bbox carte, limités côté serveur (plan interactif TUM)';
