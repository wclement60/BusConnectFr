-- Corrige la mise à jour de current_screen : toujours appliquer le nouvel écran envoyé par l'app.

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
    v_screen   TEXT;
BEGIN
    v_platform := LOWER(COALESCE(NULLIF(TRIM(p_platform), ''), 'ios'));
    IF v_platform NOT IN ('ios', 'android') THEN
        v_platform := 'ios';
    END IF;

    v_status := LOWER(COALESCE(NULLIF(TRIM(p_status), ''), 'online'));
    IF v_status NOT IN ('online', 'away', 'offline') THEN
        v_status := 'online';
    END IF;

    v_screen := NULLIF(TRIM(p_screen), '');

    IF p_user_id IS NOT NULL THEN
        INSERT INTO native_app_tracking (
            user_id, guest_token, is_guest, platform, status,
            current_screen, app_version, os_version,
            last_ping_at, session_started_at, updated_at
        )
        VALUES (
            p_user_id, NULL, FALSE, v_platform, v_status,
            v_screen, p_app_version, p_os_version,
            NOW(), NOW(), NOW()
        )
        ON CONFLICT (user_id) WHERE user_id IS NOT NULL AND is_guest = FALSE
        DO UPDATE SET
            platform = EXCLUDED.platform,
            status = EXCLUDED.status,
            current_screen = CASE
                WHEN v_screen IS NOT NULL THEN v_screen
                ELSE native_app_tracking.current_screen
            END,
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
            v_screen, p_app_version, p_os_version,
            NOW(), NOW(), NOW()
        )
        ON CONFLICT (guest_token) WHERE guest_token IS NOT NULL
        DO UPDATE SET
            platform = EXCLUDED.platform,
            status = EXCLUDED.status,
            current_screen = CASE
                WHEN v_screen IS NOT NULL THEN v_screen
                ELSE native_app_tracking.current_screen
            END,
            app_version = COALESCE(EXCLUDED.app_version, native_app_tracking.app_version),
            os_version = COALESCE(EXCLUDED.os_version, native_app_tracking.os_version),
            last_ping_at = NOW(),
            updated_at = NOW();
    END IF;
END;
$$;
