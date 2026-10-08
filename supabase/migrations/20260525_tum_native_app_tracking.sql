-- ==========================================================
-- TUM — Suivi natif iOS / Android (système indépendant du web)
-- Tables + RPC prefixées tum_native_track_*
-- Ne touche PAS à user_presence / update_user_presence
-- ==========================================================

-- ----------------------------------------------------------
-- 1. Sessions actives (heartbeat)
-- ----------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.native_app_tracking (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
    guest_token TEXT,
    is_guest BOOLEAN NOT NULL DEFAULT FALSE,
    platform TEXT NOT NULL CHECK (platform IN ('ios', 'android')),
    status TEXT NOT NULL DEFAULT 'online' CHECK (status IN ('online', 'away', 'offline')),
    current_screen TEXT,
    app_version TEXT,
    os_version TEXT,
    last_ping_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    session_started_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT native_app_tracking_identity_chk CHECK (
        (user_id IS NOT NULL AND is_guest = FALSE)
        OR (guest_token IS NOT NULL AND is_guest = TRUE)
    )
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_native_app_tracking_user
    ON public.native_app_tracking (user_id)
    WHERE user_id IS NOT NULL AND is_guest = FALSE;

CREATE UNIQUE INDEX IF NOT EXISTS idx_native_app_tracking_guest
    ON public.native_app_tracking (guest_token)
    WHERE guest_token IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_native_app_tracking_active_ping
    ON public.native_app_tracking (last_ping_at DESC)
    WHERE status <> 'offline';

CREATE INDEX IF NOT EXISTS idx_native_app_tracking_platform
    ON public.native_app_tracking (platform)
    WHERE status <> 'offline';

-- ----------------------------------------------------------
-- 2. Historique des sessions terminées
-- ----------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.native_app_tracking_log (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    tracking_id UUID,
    user_id UUID,
    guest_token TEXT,
    is_guest BOOLEAN NOT NULL DEFAULT FALSE,
    platform TEXT NOT NULL CHECK (platform IN ('ios', 'android')),
    email TEXT,
    first_name TEXT,
    last_name TEXT,
    avatar_url TEXT,
    current_screen TEXT,
    app_version TEXT,
    session_started_at TIMESTAMPTZ NOT NULL,
    session_ended_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    last_ping_at TIMESTAMPTZ,
    session_duration INTERVAL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_native_app_tracking_log_started
    ON public.native_app_tracking_log (session_started_at DESC);

CREATE INDEX IF NOT EXISTS idx_native_app_tracking_log_platform
    ON public.native_app_tracking_log (platform, session_started_at DESC);

-- ----------------------------------------------------------
-- 3. Métriques horaires (graphique admin)
-- ----------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.native_app_tracking_hourly (
    hour_bucket TIMESTAMPTZ PRIMARY KEY,
    ios_count INTEGER NOT NULL DEFAULT 0,
    android_count INTEGER NOT NULL DEFAULT 0,
    active_count INTEGER NOT NULL DEFAULT 0,
    peak_count INTEGER NOT NULL DEFAULT 0,
    recorded_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_native_app_tracking_hourly_bucket
    ON public.native_app_tracking_hourly (hour_bucket DESC);

-- ----------------------------------------------------------
-- 4. RLS
-- ----------------------------------------------------------
ALTER TABLE public.native_app_tracking ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.native_app_tracking_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.native_app_tracking_hourly ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Native tracking self upsert" ON public.native_app_tracking;
CREATE POLICY "Native tracking self upsert"
    ON public.native_app_tracking
    FOR ALL
    USING (
        (auth.uid() = user_id AND is_guest = FALSE)
        OR is_guest = TRUE
    )
    WITH CHECK (
        (auth.uid() = user_id AND is_guest = FALSE)
        OR is_guest = TRUE
    );

DROP POLICY IF EXISTS "Admins read native tracking" ON public.native_app_tracking;
CREATE POLICY "Admins read native tracking"
    ON public.native_app_tracking
    FOR SELECT
    USING (
        EXISTS (
            SELECT 1 FROM public.users u
            WHERE u.id = auth.uid() AND u.modtools = 1
        )
    );

DROP POLICY IF EXISTS "Admins read native tracking log" ON public.native_app_tracking_log;
CREATE POLICY "Admins read native tracking log"
    ON public.native_app_tracking_log
    FOR SELECT
    USING (
        EXISTS (
            SELECT 1 FROM public.users u
            WHERE u.id = auth.uid() AND u.modtools = 1
        )
    );

DROP POLICY IF EXISTS "Admins read native tracking hourly" ON public.native_app_tracking_hourly;
CREATE POLICY "Admins read native tracking hourly"
    ON public.native_app_tracking_hourly
    FOR SELECT
    USING (
        EXISTS (
            SELECT 1 FROM public.users u
            WHERE u.id = auth.uid() AND u.modtools = 1
        )
    );

GRANT SELECT, INSERT, UPDATE, DELETE ON public.native_app_tracking TO authenticated, anon;
GRANT SELECT ON public.native_app_tracking_log TO authenticated;
GRANT SELECT ON public.native_app_tracking_hourly TO authenticated;

-- ----------------------------------------------------------
-- 5. Heartbeat (apps iOS / Android)
-- ----------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tum_native_track_ping(
    p_user_id      UUID DEFAULT NULL,
    p_guest_token  TEXT DEFAULT NULL,
    p_platform     TEXT DEFAULT 'ios',
    p_status       TEXT DEFAULT 'online',
    p_screen       TEXT DEFAULT NULL,
    p_app_version  TEXT DEFAULT NULL,
    p_os_version   TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_platform TEXT;
    v_status   TEXT;
BEGIN
    v_platform := LOWER(COALESCE(NULLIF(TRIM(p_platform), ''), 'ios'));
    IF v_platform NOT IN ('ios', 'android') THEN
        v_platform := 'ios';
    END IF;

    v_status := LOWER(COALESCE(NULLIF(TRIM(p_status), ''), 'online'));
    IF v_status NOT IN ('online', 'away', 'offline') THEN
        v_status := 'online';
    END IF;

    IF p_user_id IS NOT NULL THEN
        INSERT INTO native_app_tracking (
            user_id, guest_token, is_guest, platform, status,
            current_screen, app_version, os_version,
            last_ping_at, session_started_at, updated_at
        )
        VALUES (
            p_user_id, NULL, FALSE, v_platform, v_status,
            p_screen, p_app_version, p_os_version,
            NOW(), NOW(), NOW()
        )
        ON CONFLICT (user_id) WHERE user_id IS NOT NULL AND is_guest = FALSE
        DO UPDATE SET
            platform = EXCLUDED.platform,
            status = EXCLUDED.status,
            current_screen = COALESCE(EXCLUDED.current_screen, native_app_tracking.current_screen),
            app_version = COALESCE(EXCLUDED.app_version, native_app_tracking.app_version),
            os_version = COALESCE(EXCLUDED.os_version, native_app_tracking.os_version),
            last_ping_at = NOW(),
            updated_at = NOW();
        RETURN;
    END IF;

    IF p_guest_token IS NOT NULL AND TRIM(p_guest_token) <> '' THEN
        INSERT INTO native_app_tracking (
            user_id, guest_token, is_guest, platform, status,
            current_screen, app_version, os_version,
            last_ping_at, session_started_at, updated_at
        )
        VALUES (
            NULL, TRIM(p_guest_token), TRUE, v_platform, v_status,
            p_screen, p_app_version, p_os_version,
            NOW(), NOW(), NOW()
        )
        ON CONFLICT (guest_token) WHERE guest_token IS NOT NULL
        DO UPDATE SET
            platform = EXCLUDED.platform,
            status = EXCLUDED.status,
            current_screen = COALESCE(EXCLUDED.current_screen, native_app_tracking.current_screen),
            app_version = COALESCE(EXCLUDED.app_version, native_app_tracking.app_version),
            os_version = COALESCE(EXCLUDED.os_version, native_app_tracking.os_version),
            last_ping_at = NOW(),
            updated_at = NOW();
    END IF;
END;
$$;

-- ----------------------------------------------------------
-- 6. Déconnexion + archivage
-- ----------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tum_native_track_disconnect(
    p_user_id     UUID DEFAULT NULL,
    p_guest_token TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_row native_app_tracking%ROWTYPE;
BEGIN
    IF p_user_id IS NOT NULL THEN
        SELECT * INTO v_row
        FROM native_app_tracking
        WHERE user_id = p_user_id AND is_guest = FALSE
        LIMIT 1;
    ELSIF p_guest_token IS NOT NULL THEN
        SELECT * INTO v_row
        FROM native_app_tracking
        WHERE guest_token = TRIM(p_guest_token) AND is_guest = TRUE
        LIMIT 1;
    ELSE
        RETURN;
    END IF;

    IF NOT FOUND THEN
        RETURN;
    END IF;

    INSERT INTO native_app_tracking_log (
        tracking_id, user_id, guest_token, is_guest, platform,
        email, first_name, last_name, avatar_url,
        current_screen, app_version,
        session_started_at, session_ended_at, last_ping_at, session_duration
    )
    SELECT
        v_row.id,
        v_row.user_id,
        v_row.guest_token,
        v_row.is_guest,
        v_row.platform,
        COALESCE(u.email, 'Invité'),
        COALESCE(u.first_name, 'Visiteur'),
        COALESCE(u.last_name, ''),
        u.avatar_url,
        v_row.current_screen,
        v_row.app_version,
        v_row.session_started_at,
        NOW(),
        v_row.last_ping_at,
        NOW() - v_row.session_started_at
    FROM (SELECT 1) dummy
    LEFT JOIN users u ON u.id = v_row.user_id;

    UPDATE native_app_tracking
    SET status = 'offline', last_ping_at = NOW(), updated_at = NOW()
    WHERE id = v_row.id;
END;
$$;

-- ----------------------------------------------------------
-- 7. Expiration sessions fantômes (> 6 min sans ping)
-- ----------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tum_native_track_prune_stale()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_count INTEGER := 0;
    v_row native_app_tracking%ROWTYPE;
BEGIN
    FOR v_row IN
        SELECT *
        FROM native_app_tracking
        WHERE status <> 'offline'
          AND last_ping_at < NOW() - INTERVAL '6 minutes'
    LOOP
        PERFORM tum_native_track_disconnect(
            p_user_id     => CASE WHEN v_row.is_guest THEN NULL ELSE v_row.user_id END,
            p_guest_token => CASE WHEN v_row.is_guest THEN v_row.guest_token ELSE NULL END
        );
        v_count := v_count + 1;
    END LOOP;
    RETURN v_count;
END;
$$;

-- ----------------------------------------------------------
-- 8. Liste admin — utilisateurs actifs (< 5 min)
-- ----------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tum_native_track_list_active(
    p_limit    INTEGER DEFAULT 100,
    p_offset   INTEGER DEFAULT 0,
    p_platform TEXT DEFAULT NULL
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
    PERFORM tum_native_track_prune_stale();

    RETURN QUERY
    SELECT
        t.id AS presence_id,
        t.user_id,
        t.guest_token::TEXT AS session_id,
        t.is_guest AS is_anonymous,
        COALESCE(u.email, 'Invité')::TEXT AS email,
        COALESCE(u.first_name, 'Visiteur')::TEXT AS first_name,
        COALESCE(u.last_name, '')::TEXT AS last_name,
        u.avatar_url::TEXT,
        t.status::TEXT,
        t.last_ping_at AS last_seen,
        t.session_started_at AS connected_at,
        t.current_screen::TEXT AS current_page,
        t.platform::TEXT AS device_type,
        t.platform::TEXT AS client_platform,
        CASE
            WHEN NOW() - t.last_ping_at < INTERVAL '1 minute'
                THEN NOW() - t.session_started_at
            ELSE t.last_ping_at - t.session_started_at
        END AS session_duration,
        (NOW() - t.last_ping_at < INTERVAL '1 minute') AS is_active,
        up.default_network_id::TEXT,
        n.network_name::TEXT AS default_network_name,
        NULL::TIMESTAMPTZ AS disconnected_at
    FROM native_app_tracking t
    LEFT JOIN users u ON u.id = t.user_id
    LEFT JOIN user_preferences up ON up.user_id = t.user_id
    LEFT JOIN networks n ON n.network_id = up.default_network_id
    WHERE t.status <> 'offline'
      AND t.last_ping_at > NOW() - INTERVAL '5 minutes'
      AND (
          p_platform IS NULL
          OR TRIM(p_platform) = ''
          OR t.platform = LOWER(TRIM(p_platform))
      )
    ORDER BY t.last_ping_at DESC
    OFFSET GREATEST(COALESCE(p_offset, 0), 0)
    LIMIT LEAST(GREATEST(COALESCE(p_limit, 100), 1), 500);
END;
$$;

-- ----------------------------------------------------------
-- 9. Stats admin (iOS / Android uniquement)
-- ----------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tum_native_track_stats()
RETURNS TABLE (
    total_online INTEGER,
    total_away INTEGER,
    total_active INTEGER,
    ios_count INTEGER,
    android_count INTEGER
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    PERFORM tum_native_track_prune_stale();

    RETURN QUERY
    SELECT
        COUNT(*) FILTER (WHERE status = 'online')::INTEGER AS total_online,
        COUNT(*) FILTER (WHERE status = 'away')::INTEGER AS total_away,
        COUNT(*) FILTER (
            WHERE last_ping_at > NOW() - INTERVAL '5 minutes'
        )::INTEGER AS total_active,
        COUNT(*) FILTER (WHERE platform = 'ios')::INTEGER AS ios_count,
        COUNT(*) FILTER (WHERE platform = 'android')::INTEGER AS android_count
    FROM native_app_tracking
    WHERE status <> 'offline'
      AND last_ping_at > NOW() - INTERVAL '30 minutes';
END;
$$;

-- ----------------------------------------------------------
-- 10. Snapshot horaire + graphique 24 h
-- ----------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tum_native_track_snapshot_hourly()
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_bucket TIMESTAMPTZ;
    v_ios INTEGER;
    v_android INTEGER;
    v_active INTEGER;
BEGIN
    v_bucket := date_trunc('hour', NOW());

    SELECT
        COUNT(*) FILTER (WHERE platform = 'ios' AND status <> 'offline'),
        COUNT(*) FILTER (WHERE platform = 'android' AND status <> 'offline'),
        COUNT(*) FILTER (WHERE last_ping_at > NOW() - INTERVAL '5 minutes')
    INTO v_ios, v_android, v_active
    FROM native_app_tracking
    WHERE last_ping_at > NOW() - INTERVAL '30 minutes';

    INSERT INTO native_app_tracking_hourly (
        hour_bucket, ios_count, android_count, active_count, peak_count, recorded_at
    )
    VALUES (
        v_bucket, v_ios, v_android, v_active, v_active, NOW()
    )
    ON CONFLICT (hour_bucket) DO UPDATE SET
        ios_count = EXCLUDED.ios_count,
        android_count = EXCLUDED.android_count,
        active_count = EXCLUDED.active_count,
        peak_count = GREATEST(native_app_tracking_hourly.peak_count, EXCLUDED.active_count),
        recorded_at = NOW();
END;
$$;

CREATE OR REPLACE FUNCTION public.tum_native_track_chart_24h()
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
    PERFORM tum_native_track_snapshot_hourly();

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
        (COALESCE(m.ios_count, 0) + COALESCE(m.android_count, 0))::INTEGER AS online_count,
        COALESCE(m.active_count, 0)::INTEGER AS active_count,
        COALESCE(m.peak_count, 0)::INTEGER AS peak_count
    FROM hours h
    LEFT JOIN native_app_tracking_hourly m ON m.hour_bucket = h.hour_slot
    ORDER BY h.hour_slot ASC;
END;
$$;

-- ----------------------------------------------------------
-- 11. Historique par jour (log archivé)
-- ----------------------------------------------------------
CREATE OR REPLACE FUNCTION public.tum_native_track_log_by_day(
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
        l.id AS presence_id,
        l.user_id,
        l.guest_token::TEXT AS session_id,
        l.is_guest AS is_anonymous,
        COALESCE(l.email, 'Invité')::TEXT AS email,
        COALESCE(l.first_name, 'Visiteur')::TEXT AS first_name,
        COALESCE(l.last_name, '')::TEXT AS last_name,
        l.avatar_url::TEXT,
        'offline'::TEXT AS status,
        l.last_ping_at AS last_seen,
        l.session_started_at AS connected_at,
        l.current_screen::TEXT AS current_page,
        l.platform::TEXT AS device_type,
        l.platform::TEXT AS client_platform,
        l.session_duration,
        FALSE AS is_active,
        NULL::TEXT AS default_network_id,
        NULL::TEXT AS default_network_name,
        l.session_ended_at AS disconnected_at
    FROM native_app_tracking_log l
    WHERE l.session_started_at >= v_day_start
      AND l.session_started_at < v_day_end
    ORDER BY l.session_started_at DESC
    OFFSET GREATEST(COALESCE(p_offset, 0), 0)
    LIMIT LEAST(GREATEST(COALESCE(p_limit, 100), 1), 500);
END;
$$;

-- ----------------------------------------------------------
-- 12. Grants
-- ----------------------------------------------------------
GRANT EXECUTE ON FUNCTION public.tum_native_track_ping(UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION public.tum_native_track_disconnect(UUID, TEXT) TO authenticated, anon;
GRANT EXECUTE ON FUNCTION public.tum_native_track_prune_stale() TO authenticated;
GRANT EXECUTE ON FUNCTION public.tum_native_track_list_active(INTEGER, INTEGER, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.tum_native_track_stats() TO authenticated;
GRANT EXECUTE ON FUNCTION public.tum_native_track_snapshot_hourly() TO authenticated;
GRANT EXECUTE ON FUNCTION public.tum_native_track_chart_24h() TO authenticated;
GRANT EXECUTE ON FUNCTION public.tum_native_track_log_by_day(DATE, INTEGER, INTEGER) TO authenticated;

ANALYZE public.native_app_tracking;
ANALYZE public.native_app_tracking_log;
ANALYZE public.native_app_tracking_hourly;
