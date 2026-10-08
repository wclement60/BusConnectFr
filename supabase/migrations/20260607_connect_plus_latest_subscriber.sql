-- Dernier membre CONNECT+ (social proof accueil).

ALTER TABLE public.users
    ADD COLUMN IF NOT EXISTS connect_plus_joined_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION public.users_connect_plus_joined_at_trigger()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.connect_plus_expires_at IS NOT NULL
       AND NEW.connect_plus_expires_at > NOW()
       AND (OLD.connect_plus_expires_at IS NULL OR OLD.connect_plus_expires_at <= NOW()) THEN
        NEW.connect_plus_joined_at := NOW();
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS users_connect_plus_joined_at_trg ON public.users;

CREATE TRIGGER users_connect_plus_joined_at_trg
    BEFORE UPDATE OF connect_plus_expires_at ON public.users
    FOR EACH ROW
    EXECUTE FUNCTION public.users_connect_plus_joined_at_trigger();

DROP FUNCTION IF EXISTS public.get_latest_connect_plus_subscriber();

CREATE OR REPLACE FUNCTION public.get_latest_connect_plus_subscriber()
RETURNS TABLE (
    supporter_id UUID,
    first_name TEXT,
    last_name_initial TEXT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT
        u.id AS supporter_id,
        COALESCE(
            NULLIF(TRIM(u.first_name), ''),
            NULLIF(TRIM(SPLIT_PART(u.email, '@', 1)), '')
        ) AS first_name,
        UPPER(LEFT(NULLIF(TRIM(u.last_name), ''), 1)) AS last_name_initial
    FROM public.users u
    WHERE u.connect_plus_expires_at IS NOT NULL
      AND u.connect_plus_expires_at > NOW()
      AND (
          NULLIF(TRIM(u.first_name), '') IS NOT NULL
          OR NULLIF(TRIM(u.last_name), '') IS NOT NULL
          OR NULLIF(TRIM(SPLIT_PART(u.email, '@', 1)), '') IS NOT NULL
      )
    ORDER BY
        COALESCE(u.connect_plus_joined_at, u.connect_plus_expires_at - INTERVAL '31 days') DESC
    LIMIT 1;
$$;

GRANT EXECUTE ON FUNCTION public.get_latest_connect_plus_subscriber() TO anon, authenticated;
