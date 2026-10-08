-- Liste publique des membres CONNECT+ actifs (prénom + initiale du nom uniquement).

DROP FUNCTION IF EXISTS public.list_connect_plus_supporters();

CREATE OR REPLACE FUNCTION public.list_connect_plus_supporters()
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
        LOWER(COALESCE(NULLIF(TRIM(u.first_name), ''), SPLIT_PART(u.email, '@', 1))),
        LOWER(NULLIF(TRIM(u.last_name), ''));
$$;

GRANT EXECUTE ON FUNCTION public.list_connect_plus_supporters() TO anon, authenticated;
