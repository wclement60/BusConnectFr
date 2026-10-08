-- Fiches horaires PDF TRIO 1 / TRIO 3 via Cityway Oise Mob.
-- network_code = NetworkId Cityway (perturbations + GetLines).
-- Lot 1 → 60, Lot 3 → 61 (Lot 2 = KO2/68, Lot 4 = RIO4/56 déjà en BDD).
-- agency_name aligné sur KO2 / RIO4 (écrasé par agency.txt GTFS au reimport).

UPDATE public.agency
   SET network_code = 60,
       cityway_base_url = COALESCE(cityway_base_url, 'https://api.oisemob.cityway.fr'),
       agency_name = CASE
         WHEN agency_name IS NULL
           OR agency_name = ''
           OR agency_name LIKE 'CAR_HDF_%'
         THEN 'Hauts de France Mobilités'
         ELSE agency_name
       END
 WHERE network_id = 'TRIO1';

UPDATE public.agency
   SET network_code = 61,
       cityway_base_url = COALESCE(cityway_base_url, 'https://api.oisemob.cityway.fr'),
       agency_name = CASE
         WHEN agency_name IS NULL
           OR agency_name = ''
           OR agency_name LIKE 'CAR_HDF_%'
         THEN 'Hauts de France Mobilités'
         ELSE agency_name
       END
 WHERE network_id = 'TRIO 3';
