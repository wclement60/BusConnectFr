BEGIN;
SET LOCAL statement_timeout='15s';
CREATE TEMP TABLE idfm_network_fixture (LIKE public.networks INCLUDING ALL) ON COMMIT DROP;
CREATE TEMP TABLE idfm_cancel_fixture (
 network_id text NOT NULL REFERENCES pg_temp.idfm_network_fixture(network_id),
 trip_id text NOT NULL,
 cancellation_date date NOT NULL
) ON COMMIT DROP;
DO $$ BEGIN
 BEGIN
  INSERT INTO pg_temp.idfm_cancel_fixture VALUES ('IDFM','IDFM:RATP:COU_RATP_01DIADELAI-DE_2026_Vinc02Vinc01-2','2026-10-08');
  RAISE EXCEPTION 'Expected missing network to reject cancellation';
 EXCEPTION WHEN foreign_key_violation THEN NULL;
 END;
END $$;
DO $registration$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_temp.idfm_network_fixture
    WHERE lower(btrim(network_id)) = 'idfm' AND network_id <> 'IDFM'
  ) THEN
    RAISE EXCEPTION 'IDFM network identity collision: inspect existing references before registration';
  END IF;
  INSERT INTO pg_temp.idfm_network_fixture (network_id, network_name, network_description, region)
  VALUES ('IDFM', 'Île-de-France Mobilités',
          'Métro, RER, trains, tramways et bus en Île-de-France', 'Île-de-France')
  ON CONFLICT (network_id) DO NOTHING;
END;
$registration$;
INSERT INTO pg_temp.idfm_cancel_fixture VALUES ('IDFM','IDFM:RATP:COU_RATP_01DIADELAI-DE_2026_Vinc02Vinc01-2','2026-10-08');
UPDATE pg_temp.idfm_network_fixture SET network_name='Custom administrator name',logo_url='https://example.invalid/retained-logo',has_gtfs_rt_api=true WHERE network_id='IDFM';
DO $registration$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_temp.idfm_network_fixture
    WHERE lower(btrim(network_id)) = 'idfm' AND network_id <> 'IDFM'
  ) THEN
    RAISE EXCEPTION 'IDFM network identity collision: inspect existing references before registration';
  END IF;
  INSERT INTO pg_temp.idfm_network_fixture (network_id, network_name, network_description, region)
  VALUES ('IDFM', 'Île-de-France Mobilités',
          'Métro, RER, trains, tramways et bus en Île-de-France', 'Île-de-France')
  ON CONFLICT (network_id) DO NOTHING;
END;
$registration$;
DO $$ BEGIN
 IF (SELECT count(*) FROM pg_temp.idfm_network_fixture) <> 1 OR
    NOT EXISTS(SELECT 1 FROM pg_temp.idfm_network_fixture WHERE network_id='IDFM' AND network_name='Custom administrator name' AND logo_url='https://example.invalid/retained-logo' AND has_gtfs_rt_api=true)
 THEN RAISE EXCEPTION 'Existing metadata was modified or duplicated'; END IF;
 BEGIN
  INSERT INTO pg_temp.idfm_cancel_fixture VALUES ('unknown','IDFM:RATP:COU_RATP_01DIADELAI-DE_2026_Vinc02Vinc01-2','2026-10-08');
  RAISE EXCEPTION 'Network FK protection was lost';
 EXCEPTION WHEN foreign_key_violation THEN NULL;
 END;
END $$;
DELETE FROM pg_temp.idfm_cancel_fixture;
DELETE FROM pg_temp.idfm_network_fixture;
INSERT INTO pg_temp.idfm_network_fixture(network_id,network_name) VALUES ('idfm','Existing lower-case network');
DO $case_test$ BEGIN
 BEGIN
  EXECUTE $registration_fixture$DO $registration$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_temp.idfm_network_fixture
    WHERE lower(btrim(network_id)) = 'idfm' AND network_id <> 'IDFM'
  ) THEN
    RAISE EXCEPTION 'IDFM network identity collision: inspect existing references before registration';
  END IF;
  INSERT INTO pg_temp.idfm_network_fixture (network_id, network_name, network_description, region)
  VALUES ('IDFM', 'Île-de-France Mobilités',
          'Métro, RER, trains, tramways et bus en Île-de-France', 'Île-de-France')
  ON CONFLICT (network_id) DO NOTHING;
END;
$registration$;$registration_fixture$;
  RAISE EXCEPTION 'Expected identity collision';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE 'IDFM network identity collision:%' THEN RAISE; END IF;
 END;
END $case_test$;
SELECT json_build_object('missing_parent_reproduces_23503',true,'raw_vps_trip_accepted_after_registration',true,'retry_preserves_metadata',true,'unknown_network_still_rejected',true,'case_collision_rejected',true,'production_trip_status_written',false) AS checks;
ROLLBACK;
