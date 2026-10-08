# Pipeline horaires bus (pilote STAR)

Genere des fichiers JSON d'horaires par arret depuis le GTFS PAN, pour un
chargement instantane cote app (comme `sncf-data`).

## Reseau pilote

| Champ | Valeur |
|-------|--------|
| Reseau | **STAR** (Rennes) |
| PAN dataset | `580defb1a3a7292dcfa9d33f` |
| GTFS | [GTFS_STAR_BUS_METRO_EN_COURS.zip](https://eu.ftp.opendatasoft.com/star/gtfs/GTFS_STAR_BUS_METRO_EN_COURS.zip) |

## Fichiers generes

```
out/STAR/
  manifest.json
  routes.json
  schedules/{stopId_base64url}.json
```

## Execution locale

```bash
cd scripts/bus
npm install
node build.js
SUPABASE_URL=... SUPABASE_SERVICE_KEY=... node upload.js
```

Variables :

- `PILOT_CONFIG` (defaut : `./pilot-star.json`)
- `NETWORK_ID`, `PAN_DATASET_ID`, `GTFS_URL` (override)
- `OUT_DIR`, `BUCKET` (defaut : `bus-data`)

## URL publique (app)

```
https://<project>.supabase.co/storage/v1/object/public/bus-data/STAR/manifest.json
https://<project>.supabase.co/storage/v1/object/public/bus-data/STAR/schedules/<encoded>.json
```

L'app STAR utilise `BusScheduleService` (cache disque) avant le RPC Postgres.

## Verifier que ca fonctionne

### 1. Deployer les donnees

```bash
cd scripts/bus
npm install
node build.js          # ~2 min (1787 arrets + 53444 trips)
node verify.js         # doit afficher manifest OK
SUPABASE_URL=... SUPABASE_SERVICE_KEY=... node upload.js
```

### 2. Dans l'app

1. **Profil → Application → Pilote horaires bus (STAR)**
   - Vert = bucket OK + version `generatedAt`
   - Orange = upload manquant
2. Ouvre un **arrêt STAR** → la ligne « Dernier horaire chargé » doit afficher `→ STORAGE`
3. **Mes trajets** (favori STAR) → idem `MyTrips → STORAGE`
4. **Widget** arrêt favori STAR → `Widget → STORAGE`
5. Console Xcode (DEBUG) : `🚌 [BusSchedule] ... → storage`

### 3. GitHub Actions

Workflow `bus-pilot-star.yml` — secrets `SUPABASE_URL` + `SUPABASE_SERVICE_KEY`.

## Mise a jour automatique (quotidienne)

Le workflow [`.github/workflows/bus-pilot-star.yml`](../../.github/workflows/bus-pilot-star.yml) :

- **Chaque jour a 05:00 UTC** (07:00 Paris hiver)
- Telecharge le GTFS STAR via le **PAN**
- Build les JSON locaux
- **Cree le bucket `bus-data`** s'il n'existe pas
- Upload vers Supabase (skip si GTFS inchange)
- Verifie que le manifest public repond

### Setup une seule fois (GitHub)

Les **memes secrets** que SNCF (Settings → Secrets → Actions) :

| Secret | Valeur |
|--------|--------|
| `SUPABASE_URL` | `https://feemilcayxlszizvedii.supabase.co` |
| `SUPABASE_SERVICE_KEY` | cle **service_role** du projet Supabase |

Puis : **Actions → Bus data daily (STAR) → Run workflow** (premier deploy ~30 min).

Ensuite c'est automatique. Si le GTFS STAR n'a pas change, le job finit en ~2 min sans re-upload.

### Declenchement manuel avec re-upload force

Actions → Run workflow → cocher **force_upload**.
