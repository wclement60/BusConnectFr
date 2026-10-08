-- ==========================================================
-- TUM — Ajout de la base URL Cityway sur la table `agency`
-- Permet de générer les liens vers les fiches horaires (PDF)
-- du portail Cityway associé à chaque réseau.
-- ==========================================================

ALTER TABLE public.agency
    ADD COLUMN IF NOT EXISTS cityway_base_url TEXT;

COMMENT ON COLUMN public.agency.cityway_base_url IS
    'Base URL du portail Cityway (ex: https://api.oisemob.cityway.fr) à utiliser avec network_code pour récupérer les lignes et leurs fiches horaires.';

-- Réseaux Oise Mobilité (par défaut)
UPDATE public.agency
   SET cityway_base_url = 'https://api.oisemob.cityway.fr'
 WHERE cityway_base_url IS NULL
   AND network_code IS NOT NULL;
