-- ─────────────────────────────────────────────────────────────────────────────
-- Cause racine des notifications en double (ex. 5 fois la même notif sur un seul
-- appareil) : la table device_tokens accumulait plusieurs lignes pour le même
-- appareil physique (le token APNs est renouvelé périodiquement, et l'ancienne
-- ligne n'était jamais remplacée faute de contrainte d'unicité sur device_id).
-- Les fonctions edge envoyaient alors un push à CHAQUE ligne.
--
-- Le client iOS fait déjà un upsert « on_conflict=device_id ». Pour que ce dédup
-- fonctionne réellement côté base, il faut une contrainte UNIQUE sur device_id.
-- Cette migration : 1) supprime les lignes legacy sans device_id, 2) ne garde
-- que la ligne la plus récente par device_id, 3) ajoute l'index unique.
-- ─────────────────────────────────────────────────────────────────────────────

-- 1. Supprime les lignes legacy sans device_id (créées avant l'ajout de la
--    colonne). L'appareil concerné réenregistrera son token au prochain lancement.
DELETE FROM public.device_tokens
WHERE device_id IS NULL;

-- 2. Pour chaque device_id, ne conserve que la ligne la plus récemment mise à
--    jour (à défaut d'updated_at, on départage par id).
DELETE FROM public.device_tokens t
USING (
  SELECT id
  FROM (
    SELECT
      id,
      row_number() OVER (
        PARTITION BY device_id
        ORDER BY updated_at DESC NULLS LAST, id DESC
      ) AS rn
    FROM public.device_tokens
    WHERE device_id IS NOT NULL
  ) ranked
  WHERE ranked.rn > 1
) dups
WHERE t.id = dups.id;

-- 3. Garantit 1 ligne par appareil physique. Rend l'upsert client
--    « on_conflict=device_id » réellement idempotent et empêche toute nouvelle
--    accumulation de tokens dupliqués.
CREATE UNIQUE INDEX IF NOT EXISTS device_tokens_device_id_key
  ON public.device_tokens (device_id);
