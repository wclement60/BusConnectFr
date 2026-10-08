-- ==========================================================
-- API mobile (iOS / Android) — utilisateurs en ligne
-- Évite le timeout 57014 de get_online_users (scan complet).
-- À exécuter dans Supabase SQL Editor ou via supabase db push.
-- ==========================================================

-- Index partiel : sessions actives récentes
CREATE INDEX IF NOT EXISTS idx_user_presence_active_last_seen
    ON public.user_presence (last_seen DESC)
    WHERE status <> 'offline';

CREATE INDEX IF NOT EXISTS idx_user_presence_user_id_lookup
    ON public.user_presence (user_id)
    WHERE user_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_session_history_connected_at_day
    ON public.session_history (connected_at DESC);

-- Plateforme native (ios / android) distincte du device_type web (desktop/mobile/tablet)
ALTER TABLE public.user_presence
    ADD COLUMN IF NOT EXISTS client_platform TEXT;

COMMENT ON COLUMN public.user_presence.client_platform IS
    'Plateforme cliente: ios, android (apps natives) ou web';

CREATE INDEX IF NOT EXISTS idx_user_presence_client_platform
    ON public.user_presence (client_platform)
    WHERE client_platform IS NOT NULL;

-- ----------------------------------------------------------
-- Heartbeat présence — apps iOS / Android
-- ----------------------------------------------------------
DROP FUNCTION IF EXISTS public.update_user_presence_app(UUID, TEXT, TEXT, TEXT, TEXT, TEXT);
DROP FUNCTION IF EXISTS public.mark_user_offline_app(UUID, TEXT);

CREATE OR REPLACE FUNCTION public.update_user_presence_app(
    p_user_id       UUID DEFAULT NULL,
    p_session_id    TEXT DEFAULT NULL,
    p_status        TEXT DEFAULT 'online',
    p_current_page  TEXT DEFAULT NULL,
    p_platform      TEXT DEFAULT 'ios',
    p_app_version   TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_platform TEXT;
    v_agent    TEXT;
BEGIN
    v_platform := LOWER(COALESCE(NULLIF(TRIM(p_platform), ''), 'ios'));
    IF v_platform NOT IN ('ios', 'android') THEN
        v_platform := 'ios';
    END IF;

    v_agent := 'TUM/' || v_platform;
    IF p_app_version IS NOT NULL AND TRIM(p_app_version) <> '' THEN
        v_agent := v_agent || '/' || TRIM(p_app_version);
    END IF;

    IF p_user_id IS NOT NULL THEN
        INSERT INTO user_presence (
            user_id, session_id, is_anonymous, status, last_seen, connected_at,
            current_page, user_agent, device_type, client_platform
        )
        VALUES (
            p_user_id, NULL, FALSE, p_status, NOW(), NOW(),
            p_current_page, v_agent, 'mobile', v_platform
        )
        ON CONFLICT (user_id) WHERE user_id IS NOT NULL AND is_anonymous = FALSE
        DO UPDATE SET
            status = EXCLUDED.status,
            last_seen = NOW(),
            current_page = COALESCE(EXCLUDED.current_page, user_presence.current_page),
            user_agent = EXCLUDED.user_agent,
            device_type = 'mobile',
            client_platform = EXCLUDED.client_platform;
    ELSIF p_session_id IS NOT NULL THEN
        INSERT INTO user_presence (
            user_id, session_id, is_anonymous, status, last_seen, connected_at,
            current_page, user_agent, device_type, client_platform
        )
        VALUES (
            NULL, p_session_id, TRUE, p_status, NOW(), NOW(),
            p_current_page, v_agent, 'mobile', v_platform
        )
        ON CONFLICT (session_id) WHERE session_id IS NOT NULL
        DO UPDATE SET
            status = EXCLUDED.status,
            last_seen = NOW(),
            current_page = COALESCE(EXCLUDED.current_page, user_presence.current_page),
            user_agent = EXCLUDED.user_agent,
            device_type = 'mobile',
            client_platform = EXCLUDED.client_platform;
    END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.mark_user_offline_app(
    p_user_id    UUID DEFAULT NULL,
    p_session_id TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    IF p_user_id IS NOT NULL THEN
        UPDATE user_presence
        SET status = 'offline', last_seen = NOW()
        WHERE user_id = p_user_id;
    ELSIF p_session_id IS NOT NULL THEN
        UPDATE user_presence
        SET status = 'offline', last_seen = NOW()
        WHERE session_id = p_session_id;
    END IF;
END;
$$;

-- ----------------------------------------------------------
-- Liste des utilisateurs en ligne (actifs < 5 min)
-- ----------------------------------------------------------
DROP FUNCTION IF EXISTS public.get_online_users_app(INTEGER, INTEGER);

CREATE OR REPLACE FUNCTION public.get_online_users_app(
    p_limit  INTEGER DEFAULT 100,
    p_offset INTEGER DEFAULT 0
)
RETURNS TABLE (
    presence_id UUID,
    user_id UUID,
    session_id TEXT,
    is_anonymous BOOLEAN,
    email TEXT,
    first_name TEXT,
    last_name TEXT,
    avatar_url TEXT,
    status TEXT,
    last_seen TIMESTAMPTZ,
    connected_at TIMESTAMPTZ,
    current_page TEXT,
    device_type TEXT,
    client_platform TEXT,
    session_duration INTERVAL,
    is_active BOOLEAN,
    default_network_id TEXT,
    default_network_name TEXT,
    disconnected_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    PERFORM set_config('statement_timeout', '15s', true);

    RETURN QUERY
    SELECT
        p.id AS presence_id,
        p.user_id,
        p.session_id::TEXT,
        COALESCE(p.is_anonymous, FALSE) AS is_anonymous,
        COALESCE(u.email, 'Anonyme')::TEXT AS email,
        COALESCE(u.first_name, 'Visiteur')::TEXT AS first_name,
        COALESCE(u.last_name, '')::TEXT AS last_name,
        u.avatar_url::TEXT,
        p.status::TEXT,
        p.last_seen,
        p.connected_at,
        p.current_page::TEXT,
        p.device_type::TEXT,
        p.client_platform::TEXT,
        CASE
            WHEN NOW() - p.last_seen < INTERVAL '1 minute' THEN NOW() - p.connected_at
            ELSE p.last_seen - p.connected_at
        END AS session_duration,
        (NOW() - p.last_seen < INTERVAL '1 minute') AS is_active,
        up.default_network_id::TEXT,
        n.network_name::TEXT AS default_network_name,
        NULL::TIMESTAMPTZ AS disconnected_at
    FROM user_presence p
    LEFT JOIN users u ON u.id = p.user_id
    LEFT JOIN user_preferences up ON up.user_id = p.user_id
    LEFT JOIN networks n ON n.network_id = up.default_network_id
    WHERE p.status <> 'offline'
      AND p.last_seen > NOW() - INTERVAL '5 minutes'
    ORDER BY p.last_seen DESC
    OFFSET GREATEST(COALESCE(p_offset, 0), 0)
    LIMIT LEAST(GREATEST(COALESCE(p_limit, 100), 1), 500);
END;
$$;

-- ----------------------------------------------------------
-- Statistiques de présence (fenêtre 30 min / actifs 5 min)
-- ----------------------------------------------------------
DROP FUNCTION IF EXISTS public.get_presence_stats_app();

CREATE OR REPLACE FUNCTION public.get_presence_stats_app()
RETURNS TABLE (
    total_online INTEGER,
    total_away INTEGER,
    total_active INTEGER,
    desktop_count INTEGER,
    mobile_count INTEGER,
    tablet_count INTEGER
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    PERFORM set_config('statement_timeout', '10s', true);

    RETURN QUERY
    SELECT
        COUNT(*) FILTER (
            WHERE status = 'online'
              AND last_seen > NOW() - INTERVAL '30 minutes'
        )::INTEGER AS total_online,
        COUNT(*) FILTER (
            WHERE status = 'away'
              AND last_seen > NOW() - INTERVAL '30 minutes'
        )::INTEGER AS total_away,
        COUNT(*) FILTER (
            WHERE last_seen > NOW() - INTERVAL '5 minutes'
        )::INTEGER AS total_active,
        COUNT(*) FILTER (
            WHERE device_type = 'desktop'
              AND last_seen > NOW() - INTERVAL '30 minutes'
        )::INTEGER AS desktop_count,
        COUNT(*) FILTER (
            WHERE device_type = 'mobile'
              AND last_seen > NOW() - INTERVAL '30 minutes'
        )::INTEGER AS mobile_count,
        COUNT(*) FILTER (
            WHERE device_type = 'tablet'
              AND last_seen > NOW() - INTERVAL '30 minutes'
        )::INTEGER AS tablet_count
    FROM user_presence
    WHERE last_seen > NOW() - INTERVAL '30 minutes';
END;
$$;

-- Compteurs iOS / Android pour l'admin mobile
DROP FUNCTION IF EXISTS public.get_presence_platform_stats_app();

CREATE OR REPLACE FUNCTION public.get_presence_platform_stats_app()
RETURNS TABLE (
    ios_count INTEGER,
    android_count INTEGER
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    RETURN QUERY
    SELECT
        COUNT(*) FILTER (
            WHERE client_platform = 'ios'
              AND last_seen > NOW() - INTERVAL '30 minutes'
        )::INTEGER AS ios_count,
        COUNT(*) FILTER (
            WHERE client_platform = 'android'
              AND last_seen > NOW() - INTERVAL '30 minutes'
        )::INTEGER AS android_count
    FROM user_presence
    WHERE last_seen > NOW() - INTERVAL '30 minutes';
END;
$$;

-- ----------------------------------------------------------
-- Historique horaire 24 h (table presence_history)
-- ----------------------------------------------------------
DROP FUNCTION IF EXISTS public.get_presence_history_24h_app();

CREATE OR REPLACE FUNCTION public.get_presence_history_24h_app()
RETURNS TABLE (
    hour_label TEXT,
    online_count INTEGER,
    active_count INTEGER,
    peak_count INTEGER
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    PERFORM set_config('statement_timeout', '10s', true);

    RETURN QUERY
    WITH hours AS (
        SELECT generate_series(
            date_trunc('hour', NOW() - INTERVAL '23 hours'),
            date_trunc('hour', NOW()),
            INTERVAL '1 hour'
        ) AS hour_slot
    )
    SELECT
        to_char(h.hour_slot AT TIME ZONE 'Europe/Paris', 'HH24:00')::TEXT AS hour_label,
        COALESCE(ph.online_count, 0)::INTEGER AS online_count,
        COALESCE(ph.active_count, 0)::INTEGER AS active_count,
        COALESCE(ph.peak_count, 0)::INTEGER AS peak_count
    FROM hours h
    LEFT JOIN presence_history ph ON ph.hour_bucket = h.hour_slot
    ORDER BY h.hour_slot ASC;
END;
$$;

-- ----------------------------------------------------------
-- Sessions archivées pour une journée (Europe/Paris)
-- ----------------------------------------------------------
DROP FUNCTION IF EXISTS public.get_sessions_for_date_app(DATE, INTEGER, INTEGER);

CREATE OR REPLACE FUNCTION public.get_sessions_for_date_app(
    p_date   DATE DEFAULT NULL,
    p_limit  INTEGER DEFAULT 100,
    p_offset INTEGER DEFAULT 0
)
RETURNS TABLE (
    presence_id UUID,
    user_id UUID,
    session_id TEXT,
    is_anonymous BOOLEAN,
    email TEXT,
    first_name TEXT,
    last_name TEXT,
    avatar_url TEXT,
    status TEXT,
    last_seen TIMESTAMPTZ,
    connected_at TIMESTAMPTZ,
    current_page TEXT,
    device_type TEXT,
    session_duration INTERVAL,
    is_active BOOLEAN,
    default_network_id TEXT,
    default_network_name TEXT,
    disconnected_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_target_date DATE;
    v_day_start   TIMESTAMPTZ;
    v_day_end     TIMESTAMPTZ;
BEGIN
    PERFORM set_config('statement_timeout', '20s', true);

    v_target_date := COALESCE(p_date, (NOW() AT TIME ZONE 'Europe/Paris')::DATE);
    v_day_start   := (v_target_date::TIMESTAMP) AT TIME ZONE 'Europe/Paris';
    v_day_end     := ((v_target_date + 1)::TIMESTAMP) AT TIME ZONE 'Europe/Paris';

    RETURN QUERY
    SELECT
        sh.id AS presence_id,
        sh.user_id,
        sh.session_id::TEXT,
        COALESCE(sh.is_anonymous, FALSE) AS is_anonymous,
        COALESCE(sh.email, 'Anonyme')::TEXT AS email,
        COALESCE(sh.first_name, 'Visiteur')::TEXT AS first_name,
        COALESCE(sh.last_name, '')::TEXT AS last_name,
        sh.avatar_url::TEXT,
        COALESCE(sh.status, 'offline')::TEXT AS status,
        sh.last_seen,
        sh.connected_at,
        sh.current_page::TEXT,
        sh.device_type::TEXT,
        sh.session_duration,
        FALSE AS is_active,
        NULL::TEXT AS default_network_id,
        NULL::TEXT AS default_network_name,
        sh.disconnected_at
    FROM session_history sh
    WHERE sh.connected_at >= v_day_start
      AND sh.connected_at < v_day_end
    ORDER BY sh.connected_at DESC
    OFFSET GREATEST(COALESCE(p_offset, 0), 0)
    LIMIT LEAST(GREATEST(COALESCE(p_limit, 100), 1), 500);
END;
$$;

GRANT EXECUTE ON FUNCTION public.update_user_presence_app(UUID, TEXT, TEXT, TEXT, TEXT, TEXT) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION public.mark_user_offline_app(UUID, TEXT) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION public.get_online_users_app(INTEGER, INTEGER) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_presence_stats_app() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_presence_platform_stats_app() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_presence_history_24h_app() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_sessions_for_date_app(DATE, INTEGER, INTEGER) TO authenticated;

ANALYZE public.user_presence;
ANALYZE public.session_history;
ANALYZE public.presence_history;
