-- ==========================================================
-- Colonne schedule_source + tables de mapping Cityway (optionnel).
-- Horaires = GTFS partout ; aucun réseau forcé en `cityway`.
-- ==========================================================

ALTER TABLE public.agency
    ADD COLUMN IF NOT EXISTS schedule_source TEXT NOT NULL DEFAULT 'gtfs';

COMMENT ON COLUMN public.agency.schedule_source IS
    'gtfs = import GTFS classique ; cityway = horaires/shapes via API Cityway (optionnel).';

-- AXO (et le reste) restent en GTFS.
UPDATE public.agency
   SET schedule_source = 'gtfs'
 WHERE network_id = 'AXO';

-- route_id TUM ↔ LineId Cityway (favoris lignes inchangés)
CREATE TABLE IF NOT EXISTS public.cityway_route_map (
    network_id      TEXT NOT NULL,
    route_id        TEXT NOT NULL,
    cityway_line_id BIGINT NOT NULL,
    line_number     TEXT,
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (network_id, route_id)
);

CREATE UNIQUE INDEX IF NOT EXISTS cityway_route_map_cw_uidx
    ON public.cityway_route_map (network_id, cityway_line_id);

-- stop_id TUM ↔ StopId Cityway (favoris arrêts inchangés)
CREATE TABLE IF NOT EXISTS public.cityway_stop_map (
    network_id         TEXT NOT NULL,
    stop_id            TEXT NOT NULL,
    cityway_stop_id    BIGINT NOT NULL,
    cityway_logical_id BIGINT,
    stop_name          TEXT,
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (network_id, stop_id)
);

CREATE UNIQUE INDEX IF NOT EXISTS cityway_stop_map_cw_uidx
    ON public.cityway_stop_map (network_id, cityway_stop_id);

CREATE INDEX IF NOT EXISTS cityway_stop_map_logical_idx
    ON public.cityway_stop_map (network_id, cityway_logical_id);

-- VJourneyId du jour → trip_id TUM (binding Server R exact, anti soft-match)
CREATE TABLE IF NOT EXISTS public.cityway_vj_trip_map (
    network_id     TEXT NOT NULL,
    service_date   DATE NOT NULL,
    v_journey_id   BIGINT NOT NULL,
    trip_id        TEXT NOT NULL,
    route_id       TEXT,
    direction_id   INT,
    cityway_line_id BIGINT,
    departure_mins INT,
    updated_at     TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (network_id, service_date, v_journey_id)
);

CREATE INDEX IF NOT EXISTS cityway_vj_trip_map_trip_idx
    ON public.cityway_vj_trip_map (network_id, service_date, trip_id);

-- Shapes Cityway (WKT) par ligne / sens — cache, n’écrase pas shapes GTFS
CREATE TABLE IF NOT EXISTS public.cityway_line_shapes (
    network_id      TEXT NOT NULL,
    route_id        TEXT NOT NULL,
    direction_id    INT NOT NULL, -- GTFS 0/1 (= Cityway Direction - 1)
    cityway_line_id BIGINT NOT NULL,
    color           TEXT,
    shape_wkt       TEXT NOT NULL,
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (network_id, route_id, direction_id)
);

ALTER TABLE public.cityway_route_map ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cityway_stop_map ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cityway_vj_trip_map ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cityway_line_shapes ENABLE ROW LEVEL SECURITY;

-- Lecture publique (app + widgets) ; écriture = service role (edge sync)
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE tablename = 'cityway_route_map' AND policyname = 'cityway_route_map_read'
    ) THEN
        CREATE POLICY cityway_route_map_read ON public.cityway_route_map
            FOR SELECT TO anon, authenticated USING (true);
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE tablename = 'cityway_stop_map' AND policyname = 'cityway_stop_map_read'
    ) THEN
        CREATE POLICY cityway_stop_map_read ON public.cityway_stop_map
            FOR SELECT TO anon, authenticated USING (true);
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE tablename = 'cityway_vj_trip_map' AND policyname = 'cityway_vj_trip_map_read'
    ) THEN
        CREATE POLICY cityway_vj_trip_map_read ON public.cityway_vj_trip_map
            FOR SELECT TO anon, authenticated USING (true);
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE tablename = 'cityway_line_shapes' AND policyname = 'cityway_line_shapes_read'
    ) THEN
        CREATE POLICY cityway_line_shapes_read ON public.cityway_line_shapes
            FOR SELECT TO anon, authenticated USING (true);
    END IF;
END $$;

GRANT SELECT ON public.cityway_route_map TO anon, authenticated;
GRANT SELECT ON public.cityway_stop_map TO anon, authenticated;
GRANT SELECT ON public.cityway_vj_trip_map TO anon, authenticated;
GRANT SELECT ON public.cityway_line_shapes TO anon, authenticated;
