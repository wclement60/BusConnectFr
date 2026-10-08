# Pipeline de donnees SNCF

Genere les JSON consommes par l'ecran "Horaires train" de l'app TUM, depuis le
GTFS SNCF Open Data, et les pousse vers un bucket Supabase Storage public.

## Fichiers generes

| Fichier | Contenu |
|---------|---------|
| `sncf_lines.json` | Index des lignes par region (`byRegion`) + `generatedAt` |
| `sncf_stations.json` | Index des gares -> lignes (autocomplete + itineraire) + `generatedAt` |
| `lines/<hash>.json` | Detail d'une ligne : trips, arrets, dates de circulation |

`<hash>` = 12 premiers caracteres du MD5 du `route_id` (identique au web).

## Execution locale

```bash
cd scripts/sncf
npm install
node build.js            # -> ./out/
SUPABASE_URL=... SUPABASE_SERVICE_KEY=... node upload.js
```

Variables d'environnement :

- `GTFS_URL` (defaut : `https://eu.ftp.opendatasoft.com/sncf/plandata/Export_OpenData_SNCF_GTFS_NewTripId.zip`)
- `OUT_DIR` (defaut : `./out`)
- `SUPABASE_URL`, `SUPABASE_SERVICE_KEY` (obligatoires pour l'upload)
- `BUCKET` (defaut : `sncf-data`)

## Mise a jour automatique (quotidienne)

Le workflow [`.github/workflows/sncf-daily.yml`](../../.github/workflows/sncf-daily.yml)
lance `build.js` puis `upload.js` chaque jour a 04:15 UTC.

### Setup requis (une seule fois)

1. **Bucket Storage** : creer un bucket **public** nomme `sncf-data` dans le projet
   Supabase (`upload.js` le cree automatiquement s'il manque, mais le creer a la main
   permet de verifier qu'il est bien public).
2. **Secrets GitHub** (repo Settings -> Secrets and variables -> Actions) :
   - `SUPABASE_URL` = `https://feemilcayxlszizvedii.supabase.co`
   - `SUPABASE_SERVICE_KEY` = la cle `service_role` du projet (ne jamais committer).

## URLs publiques (lues par l'app)

```
https://<project>.supabase.co/storage/v1/object/public/sncf-data/sncf_lines.json
https://<project>.supabase.co/storage/v1/object/public/sncf-data/sncf_stations.json
https://<project>.supabase.co/storage/v1/object/public/sncf-data/lines/<hash>.json
```

L'app verifie le champ `generatedAt` pour invalider son cache local quand de
nouvelles donnees sont publiees.
