-- Fonction LÉGÈRE dédiée à TUM iOS (n'affecte PAS bus-connect).
-- bus-connect continue d'appeler get_network_map_data (version complète).
-- TUM appelle get_network_map_data_light (sans agrégation shapes → pas de timeout 57014).

CREATE OR REPLACE FUNCTION public.get_network_map_data_light(p_network_id TEXT)
RETURNS JSON
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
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
        'shapes', '{}'::json
    ) INTO result;

    RETURN result;
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_network_map_data_light(TEXT) TO anon, authenticated;

COMMENT ON FUNCTION public.get_network_map_data_light IS
'TUM iOS : routes + arrêts + mapping shape_ids. Tracés via plan_interactif_shapes_* côté client.';

-- Restaure get_network_map_data pour bus-connect si la version light avait été déployée par erreur.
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

COMMENT ON FUNCTION public.get_network_map_data IS
'bus-connect : données complètes plan interactif (inclut shapes). Peut timeout sur gros réseaux.';
