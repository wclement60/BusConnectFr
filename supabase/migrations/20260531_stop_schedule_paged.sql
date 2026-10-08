-- ============================================================================
-- stop_schedule_get_trips_paged
--
-- Horaires arrêt paginés (écran StopScheduleView TUM).
--
-- PERF (hubs denses type STAR / République — 17 stop_ids, 500+ passages/jour) :
--   1. Index composite stop_times (network_id, stop_id, departure_time)
--   2. On part de stop_times filtré par arrêt (pas de scan global services)
--   3. Plafond par stop_id (ROW_NUMBER) avant dédoublonnage global → évite de
--      trier/dédoublonner des milliers de lignes pour n'en renvoyer que 20
--   4. Pas de branche "veille après minuit" après 06:00 (inutile)
--   5. JOIN services (hash) au lieu de EXISTS corrélé
--
-- Pagination : le client demande p_limit + 1 lignes pour détecter hasMore.
-- ============================================================================

CREATE INDEX IF NOT EXISTS idx_stop_times_network_stop_departure
  ON public.stop_times (network_id, stop_id, departure_time);

DROP FUNCTION IF EXISTS public.stop_schedule_get_trips_paged(
  TEXT, TEXT[], TEXT, TEXT, INT, TEXT, TEXT[], INT, INT
);

CREATE OR REPLACE FUNCTION public.stop_schedule_get_trips_paged(
  p_network_id TEXT,
  p_stop_ids TEXT[],
  p_current_time TEXT,
  p_current_date TEXT,
  p_day_of_week INT,
  p_primary_stop_id TEXT DEFAULT NULL,
  p_route_ids TEXT[] DEFAULT NULL,
  p_limit INT DEFAULT 20,
  p_offset INT DEFAULT 0
)
RETURNS TABLE (
  trip_id TEXT,
  departure_time TEXT,
  route_short_name TEXT,
  route_color TEXT,
  trip_headsign TEXT,
  route_id TEXT,
  route_type INT,
  stop_id TEXT,
  stop_sequence INT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH cfg AS (
    SELECT
      p_current_date::date       AS d_today,
      (p_current_date::date - 1) AS d_yday,
      ((p_day_of_week + 6) % 7)  AS dow_yday,
      GREATEST(COALESCE(array_length(p_stop_ids, 1), 1), 1) AS stop_count,
      (split_part(p_current_time, ':', 1)::int * 3600
        + split_part(p_current_time, ':', 2)::int * 60
        + COALESCE(NULLIF(split_part(p_current_time, ':', 3), ''), '0')::int) AS threshold_secs,
      -- Plafond brut par stop : scale avec offset/limit, min 40, max 180
      LEAST(
        180,
        GREATEST(
          40,
          ((GREATEST(COALESCE(p_offset, 0), 0) + GREATEST(COALESCE(p_limit, 20), 1) + 20) * 4
            / GREATEST(COALESCE(array_length(p_stop_ids, 1), 1), 1)) + 30
        )
      )::int AS per_stop_cap,
      -- Courses veille ≥ 24h : seulement avant 06:00 local
      (split_part(p_current_time, ':', 1)::int < 6) AS include_overnight
  ),
  services_today AS (
    SELECT c.service_id
    FROM calendar c, cfg
    WHERE c.network_id = p_network_id
      AND c.start_date <= cfg.d_today AND c.end_date >= cfg.d_today
      AND CASE p_day_of_week
        WHEN 0 THEN c.sunday  WHEN 1 THEN c.monday   WHEN 2 THEN c.tuesday
        WHEN 3 THEN c.wednesday WHEN 4 THEN c.thursday WHEN 5 THEN c.friday
        WHEN 6 THEN c.saturday ELSE false END
      AND NOT EXISTS (
        SELECT 1 FROM calendar_dates cd
        WHERE cd.service_id = c.service_id AND cd.network_id = c.network_id
          AND cd.date = cfg.d_today AND cd.exception_type = 2)
    UNION
    SELECT cd.service_id
    FROM calendar_dates cd, cfg
    WHERE cd.network_id = p_network_id AND cd.date = cfg.d_today AND cd.exception_type = 1
  ),
  services_yday AS (
    SELECT c.service_id
    FROM calendar c, cfg
    WHERE cfg.include_overnight
      AND c.network_id = p_network_id
      AND c.start_date <= cfg.d_yday AND c.end_date >= cfg.d_yday
      AND CASE cfg.dow_yday
        WHEN 0 THEN c.sunday  WHEN 1 THEN c.monday   WHEN 2 THEN c.tuesday
        WHEN 3 THEN c.wednesday WHEN 4 THEN c.thursday WHEN 5 THEN c.friday
        WHEN 6 THEN c.saturday ELSE false END
      AND NOT EXISTS (
        SELECT 1 FROM calendar_dates cd
        WHERE cd.service_id = c.service_id AND cd.network_id = c.network_id
          AND cd.date = cfg.d_yday AND cd.exception_type = 2)
    UNION
    SELECT cd.service_id
    FROM calendar_dates cd, cfg
    WHERE cfg.include_overnight
      AND cd.network_id = p_network_id AND cd.date = cfg.d_yday AND cd.exception_type = 1
  ),
  -- Candidats du jour : plafond par stop_id avant agrégation globale
  cand_today_raw AS (
    SELECT
      st.trip_id, st.departure_time, st.stop_id, st.stop_sequence,
      (split_part(st.departure_time, ':', 1)::int * 3600
        + split_part(st.departure_time, ':', 2)::int * 60
        + COALESCE(NULLIF(split_part(st.departure_time, ':', 3), ''), '0')::int) AS eff_secs,
      ROW_NUMBER() OVER (
        PARTITION BY st.stop_id
        ORDER BY st.departure_time, st.trip_id
      ) AS rn
    FROM stop_times st, cfg
    WHERE st.network_id = p_network_id
      AND st.stop_id = ANY(p_stop_ids)
      AND st.departure_time >= p_current_time
  ),
  cand_today AS (
    SELECT trip_id, departure_time, stop_id, stop_sequence, eff_secs
    FROM cand_today_raw c, cfg
    WHERE c.rn <= cfg.per_stop_cap
  ),
  cand_yday_raw AS (
    SELECT
      st.trip_id, st.departure_time, st.stop_id, st.stop_sequence,
      (split_part(st.departure_time, ':', 1)::int * 3600
        + split_part(st.departure_time, ':', 2)::int * 60
        + COALESCE(NULLIF(split_part(st.departure_time, ':', 3), ''), '0')::int) - 86400 AS eff_secs,
      ROW_NUMBER() OVER (
        PARTITION BY st.stop_id
        ORDER BY st.departure_time, st.trip_id
      ) AS rn
    FROM stop_times st, cfg
    WHERE cfg.include_overnight
      AND st.network_id = p_network_id
      AND st.stop_id = ANY(p_stop_ids)
      AND st.departure_time >= '24:00:00'
  ),
  cand_yday AS (
    SELECT trip_id, departure_time, stop_id, stop_sequence, eff_secs
    FROM cand_yday_raw c, cfg
    WHERE c.rn <= cfg.per_stop_cap
  ),
  enriched AS (
    SELECT
      c.trip_id, c.departure_time, r.route_short_name, r.route_color,
      t.trip_headsign, t.route_id, r.route_type::int AS route_type,
      c.stop_id, c.stop_sequence, c.eff_secs,
      (c.stop_id = COALESCE(p_primary_stop_id, ''))::int AS is_primary
    FROM cand_today c
    JOIN trips t         ON t.trip_id = c.trip_id AND t.network_id = p_network_id
    JOIN services_today s ON s.service_id = t.service_id
    JOIN routes r        ON r.route_id = t.route_id AND r.network_id = p_network_id
    WHERE (r.etat IS NULL OR r.etat = 1)
      AND (p_route_ids IS NULL OR t.route_id = ANY(p_route_ids))

    UNION ALL

    SELECT
      c.trip_id, c.departure_time, r.route_short_name, r.route_color,
      t.trip_headsign, t.route_id, r.route_type::int AS route_type,
      c.stop_id, c.stop_sequence, c.eff_secs,
      (c.stop_id = COALESCE(p_primary_stop_id, ''))::int AS is_primary
    FROM cand_yday c
    JOIN trips t        ON t.trip_id = c.trip_id AND t.network_id = p_network_id
    JOIN services_yday s ON s.service_id = t.service_id
    JOIN routes r       ON r.route_id = t.route_id AND r.network_id = p_network_id
    WHERE (r.etat IS NULL OR r.etat = 1)
      AND (p_route_ids IS NULL OR t.route_id = ANY(p_route_ids))
  ),
  flt AS (
    SELECT e.* FROM enriched e, cfg WHERE e.eff_secs >= cfg.threshold_secs
  ),
  dedup_trip AS (
    SELECT DISTINCT ON (trip_id) *
    FROM flt
    ORDER BY trip_id, is_primary DESC, eff_secs
  ),
  dedup_service AS (
    SELECT DISTINCT ON (route_id, departure_time, upper(btrim(coalesce(trip_headsign, '')))) *
    FROM dedup_trip
    ORDER BY route_id, departure_time, upper(btrim(coalesce(trip_headsign, ''))),
             is_primary DESC, eff_secs, trip_id
  )
  SELECT
    trip_id, departure_time, route_short_name, route_color, trip_headsign,
    route_id, route_type, stop_id, stop_sequence
  FROM dedup_service
  ORDER BY eff_secs, trip_id
  OFFSET GREATEST(COALESCE(p_offset, 0), 0)
  LIMIT  GREATEST(COALESCE(p_limit, 20), 1);
$$;

GRANT EXECUTE ON FUNCTION public.stop_schedule_get_trips_paged(
  TEXT, TEXT[], TEXT, TEXT, INT, TEXT, TEXT[], INT, INT
) TO anon, authenticated, service_role;

COMMENT ON FUNCTION public.stop_schedule_get_trips_paged IS
  'Horaires arrêt paginés (hub denses STAR/République) — stop_times indexé, plafond par arrêt, dédoublonnage limité.';
