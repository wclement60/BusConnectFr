# Import HUB → `cityway_vj_trip_map` (TOHM / Cityway Server R)

Binding exact `VJourneyId` Server R → `trip_id` GTFS, **sans** passer
`agency.schedule_source` en `cityway` (les horaires restent GTFS).

## Mapping offre HUB

| Fichier | Colonne | → BDD |
|---|---|---|
| `COURSE.TXT` | `Numero` / `IDCO` | `v_journey_id` |
| `COURSE_OPERATION.TXT` | `Code opération` | `trip_id` |
| `COURSE_DATE.TXT` | `Date` | `service_date` |
| `COURSE.TXT` | `Ligne` / `Sens` / `Heure` | `route_id` / `direction_id` / `departure_mins` |

## 1. Générer le CSV

```bash
python3 scripts/import_hub_vj_trip_map.py \
  --hub "/Users/weibel/Downloads/Download_offre-tc_TOHM_NoDataFormat_OPENDATA/PT_TH_OFFER_TOHM_hub_20260731_724_OPENDATA" \
  --network-id TOHM \
  --out /tmp/cityway_vj_trip_map_tohm.csv
```

Vérifier que `network_id` en BDD est bien `TOHM` (casse normalisée côté app).

## 2. Upsert Supabase

```bash
python3 scripts/import_hub_vj_trip_map.py \
  --hub "…/PT_TH_OFFER_TOHM_hub_…" \
  --network-id TOHM \
  --out /tmp/cityway_vj_trip_map_tohm.csv \
  --upsert \
  --supabase-url "$SUPABASE_URL" \
  --service-key "$SB_SERVICE_KEY"
```

PK : `(network_id, service_date, v_journey_id)` — ré-import = mise à jour.

## 3. App

`CitywaySDHTripIdResolver` lit d’abord `cityway_vj_trip_map` (même si
`schedule_source = gtfs`). Plus besoin d’heuristique Aimed/GPS pour coller le bus.

## À rejouer

À chaque nouvelle offre HUB (mensuelle / trimestrielle).
