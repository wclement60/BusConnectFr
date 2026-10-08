-- ============================================================================
-- get_trip_stop_pattern
--
-- Retourne le MOTIF d'arrêts ordonné (stop_sequence croissant) d'un trajet,
-- avec coordonnées + nom de chaque arrêt. Utilisé par l'Edge Function
-- `notify-bus-approaching` pour déterminer l'arrêt situé juste AVANT l'arrêt
-- de départ d'un favori (logique « bus à 1 arrêt »).
--
-- Choix du trip représentatif :
--   1) le trip_id stocké dans le favori, s'il dessert toujours l'arrêt de départ
--      (le trip_id GTFS peut disparaître après un import de données) ;
--   2) sinon, n'importe quel trip de la même ligne (+ direction si fournie)
--      qui dessert l'arrêt de départ.
--
-- La comparaison de direction est faite en TEXT pour tolérer un schéma où
-- trips.direction_id serait int OU text.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_trip_stop_pattern(
  p_network_id        TEXT,
  p_trip_id           TEXT,
  p_route_id          TEXT,
  p_direction_id      INT,
  p_departure_stop_id TEXT
)
RETURNS TABLE (
  stop_id       TEXT,
  stop_sequence INT,
  stop_lat      DOUBLE PRECISION,
  stop_lon      DOUBLE PRECISION,
  stop_name     TEXT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH stored AS (
    SELECT p_trip_id AS trip_id
    WHERE p_trip_id IS NOT NULL
      AND EXISTS (
        SELECT 1 FROM stop_times st
        WHERE st.network_id = p_network_id
          AND st.trip_id = p_trip_id
          AND st.stop_id = p_departure_stop_id
      )
  ),
  fallback AS (
    SELECT t.trip_id
    FROM trips t
    JOIN stop_times st
      ON st.network_id = t.network_id AND st.trip_id = t.trip_id
    WHERE t.network_id = p_network_id
      AND t.route_id = p_route_id
      AND (p_direction_id IS NULL OR t.direction_id::text = p_direction_id::text)
      AND st.stop_id = p_departure_stop_id
    ORDER BY t.trip_id
    LIMIT 1
  ),
  pick AS (
    SELECT COALESCE(
      (SELECT trip_id FROM stored LIMIT 1),
      (SELECT trip_id FROM fallback LIMIT 1)
    ) AS trip_id
  )
  SELECT
    st.stop_id,
    st.stop_sequence::int,
    s.stop_lat::double precision,
    s.stop_lon::double precision,
    s.stop_name::text
  FROM pick
  JOIN stop_times st
    ON st.network_id = p_network_id AND st.trip_id = pick.trip_id
  LEFT JOIN stops s
    ON s.network_id = p_network_id AND s.stop_id = st.stop_id
  WHERE pick.trip_id IS NOT NULL
  ORDER BY st.stop_sequence;
$$;

GRANT EXECUTE ON FUNCTION public.get_trip_stop_pattern(TEXT, TEXT, TEXT, INT, TEXT)
  TO anon, authenticated, service_role;

COMMENT ON FUNCTION public.get_trip_stop_pattern IS
  'Motif d''arrêts ordonné (coords + nom) d''un trajet, pour la logique « bus à 1 arrêt » des notifications favorites.';
