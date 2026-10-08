-- Un favori créé depuis la grille Cityway doit conserver les informations
-- nécessaires à son affichage. Les VJourneyId sont propres à Cityway et le
-- mapping journalier vers le GTFS peut être indisponible.
ALTER TABLE public.favorite_trips
    ADD COLUMN IF NOT EXISTS cityway_vjourney_id BIGINT,
    ADD COLUMN IF NOT EXISTS scheduled_departure_time TEXT,
    ADD COLUMN IF NOT EXISTS scheduled_arrival_time TEXT;

COMMENT ON COLUMN public.favorite_trips.cityway_vjourney_id IS
    'Identifiant Cityway de la course au moment de la mise en favori.';

COMMENT ON COLUMN public.favorite_trips.scheduled_departure_time IS
    'Heure théorique de départ affichée lors de la mise en favori (HH:MM[:SS]).';

COMMENT ON COLUMN public.favorite_trips.scheduled_arrival_time IS
    'Heure théorique d''arrivée affichée lors de la mise en favori (HH:MM[:SS]).';
