-- Revert application/API writers before restoring legacy GTFS relationships.
-- NOT VALID preserves any new externally sourced identifiers already saved.
-- It enforces the legacy FK on FUTURE writes without deleting existing data.
-- Validate later only after those identifiers have been reconciled deliberately.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';
DO $rollback$
DECLARE row record; actual text;
BEGIN
  FOR row IN SELECT * FROM (VALUES
    ('admin_trip_notifications','admin_trip_notifications_trip_id_network_id_fkey','FOREIGN KEY (trip_id, network_id) REFERENCES trips(trip_id, network_id) ON DELETE CASCADE'),
    ('cancelled_trips','cancelled_trips_trip_id_network_id_fkey','FOREIGN KEY (trip_id, network_id) REFERENCES trips(trip_id, network_id) ON DELETE CASCADE'),
    ('exceptional_departures','exceptional_departures_exceptional_departure_stop_id_netwo_fkey','FOREIGN KEY (exceptional_departure_stop_id, network_id) REFERENCES stops(stop_id, network_id)'),
    ('exceptional_departures','exceptional_departures_original_departure_stop_id_network__fkey','FOREIGN KEY (original_departure_stop_id, network_id) REFERENCES stops(stop_id, network_id)'),
    ('exceptional_terminus','exceptional_terminus_exceptional_terminus_stop_id_network__fkey','FOREIGN KEY (exceptional_terminus_stop_id, network_id) REFERENCES stops(stop_id, network_id)'),
    ('exceptional_terminus','exceptional_terminus_original_terminus_stop_id_network_id_fkey','FOREIGN KEY (original_terminus_stop_id, network_id) REFERENCES stops(stop_id, network_id)'),
    ('user_reports','user_reports_network_id_route_id_fkey','FOREIGN KEY (network_id, route_id) REFERENCES routes(network_id, route_id)'),
    ('user_reports','user_reports_network_id_stop_id_fkey','FOREIGN KEY (network_id, stop_id) REFERENCES stops(network_id, stop_id)'),
    ('user_reports','user_reports_network_id_trip_id_fkey','FOREIGN KEY (network_id, trip_id) REFERENCES trips(network_id, trip_id)')
  ) AS expected(table_name,constraint_name,definition) LOOP
    SELECT pg_get_constraintdef(oid) INTO actual FROM pg_constraint
      WHERE conrelid=format('public.%I',row.table_name)::regclass AND conname=row.constraint_name;
    IF actual IS NOT NULL THEN
      IF actual <> row.definition AND actual <> row.definition || ' NOT VALID' THEN RAISE EXCEPTION 'Unexpected constraint definition: %.%',row.table_name,row.constraint_name; END IF;
      CONTINUE;
    END IF;
    EXECUTE format('ALTER TABLE public.%I ADD CONSTRAINT %I %s NOT VALID',row.table_name,row.constraint_name,row.definition);
  END LOOP;
END;
$rollback$;
COMMIT;
