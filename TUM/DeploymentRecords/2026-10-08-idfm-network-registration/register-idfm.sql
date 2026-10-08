-- IDFM was originally a virtual API network in iOS. Its VPS timetable now
-- needs the same descriptive parent row as other administered networks.
-- Keep all schedule tables, FK constraints, RLS, realtime settings and
-- existing administrator metadata unchanged. No trip status is written.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '15s';
DO $registration$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.networks
    WHERE lower(btrim(network_id)) = 'idfm' AND network_id <> 'IDFM'
  ) THEN
    RAISE EXCEPTION 'IDFM network identity collision: inspect existing references before registration';
  END IF;
  INSERT INTO public.networks (network_id, network_name, network_description, region)
  VALUES ('IDFM', 'Île-de-France Mobilités',
          'Métro, RER, trains, tramways et bus en Île-de-France', 'Île-de-France')
  ON CONFLICT (network_id) DO NOTHING;
END;
$registration$;
COMMIT;
