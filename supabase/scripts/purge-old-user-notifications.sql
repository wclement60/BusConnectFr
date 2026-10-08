-- Garde uniquement les notifications créées aujourd'hui (Europe/Paris).
-- À exécuter dans Supabase → SQL Editor, ou via :
--   supabase db query --linked --yes -f supabase/scripts/purge-old-user-notifications.sql

-- Aperçu avant suppression
SELECT
    COUNT(*) FILTER (
        WHERE (created_at AT TIME ZONE 'Europe/Paris')::date
            = (now() AT TIME ZONE 'Europe/Paris')::date
    ) AS a_garder,
    COUNT(*) FILTER (
        WHERE (created_at AT TIME ZONE 'Europe/Paris')::date
            < (now() AT TIME ZONE 'Europe/Paris')::date
    ) AS a_supprimer
FROM public.user_notifications;

DELETE FROM public.user_notifications
WHERE (created_at AT TIME ZONE 'Europe/Paris')::date
    < (now() AT TIME ZONE 'Europe/Paris')::date;

-- Vérification
SELECT COUNT(*) AS restantes FROM public.user_notifications;
