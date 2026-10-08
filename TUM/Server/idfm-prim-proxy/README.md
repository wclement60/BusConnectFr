# BusConnect — proxy temps réel IDFM

Projet Vercel Node.js indépendant du site BusConnect. Aucun frontend, aucune dépendance Next.js, aucun accès à Supabase ou à une BDD. Le brouillon du proxy dans le checkout du site a été retiré ; le site principal n'a pas été redéployé.

## Production et configuration serveur

Mis à jour le 8 octobre 2026 sur le projet Vercel `busconnect/bus-connect-idfm-api`, avec le preset **Other** et Node.js 24. Production : [bus-connect-idfm-api.vercel.app](https://bus-connect-idfm-api.vercel.app). Déploiement : `dpl_DPfSxNGdawirJLFgi59pLMoh4bFk` (READY). `/api/idfm/gtfs` est la source principale des courses IDFM en direct ; `/api/idfm/realtime` (PRIM) et `/api/idfm/transit` restent les compléments.

`PRIM_API_KEY` et `TRANSIT_API_KEY` sont configurés comme secrets sensibles en production. Leurs valeurs restent côté serveur, absentes des sources et de l'app iOS. Ne jamais les placer dans une variable `NEXT_PUBLIC_*` ou une commande contenant leur valeur. Ce dossier est la source du projet dédié ; ne pas le lier au projet du site principal.

La fonction utilise l'API Web Standard officielle de Vercel : [Node.js runtime](https://vercel.com/docs/functions/runtimes/node-js). Aucun stockage ni changement de BDD n'a été ajouté. Le [compte rendu de déploiement](../../DeploymentRecords/2026-09-27-idfm-api/prim-realtime.md) décrit les consommateurs iOS et les validations.

## Flux principal Bus Tracker

`GET /api/idfm/gtfs?routeId=IDFM:C01680`

Cet endpoint utilise le même flux IDFM public que la [configuration Île-de-France de Bus Tracker](https://github.com/kevinbioj/bus-tracker-2/blob/2190186084a8cdffd77f31af260321e1ab2b94a6/providers/gtfs/configurations/region-idf.mjs) : `http://gtfsidfm.clarifygdps.com/gtfs-rt-trips-idfm`, publié pour utilisation en ligne gratuite par [Jouca/IDFM_GTFS-RT](https://github.com/Jouca/IDFM_GTFS-RT). L'URL amont est fixe, sans clé ni donnée utilisateur. Aucun code de Bus Tracker n'est copié ; le décodage utilise le paquet officiel MobilityData `gtfs-realtime-bindings@1.1.1` (Apache-2.0).

Le producteur agrège les prévisions et peut en reconstruire à partir des horaires planifiés et de retards antérieurs. Ce sont donc les **prévisions du producteur**, pas des observations GPS. Le serveur transmet les `event.time` explicitement publiés, sans propager lui-même un retard. Il n'expose pas les courses `CANCELED` du producteur : celui-ci a historiquement déduit certaines suppressions de l'absence d'une course, et le flux ne permet pas de vérifier la provenance de chaque annulation. Les mises à jour `NO_DATA` restent ignorées ; une prévision absente ne signifie jamais un arrêt supprimé.

Les visites explicitement marquées `SKIPPED` sont transmises séparément dans `skippedStops`, avec l'identifiant brut de course, le jour de service, la ligne, l'arrêt et sa séquence (y compris zéro). Elles peuvent ne contenir aucune heure : le serveur n'en fabrique pas et ne les utilise pas comme ancres de position. L'app marque seulement la visite correspondante du GTFS publié comme non desservie, après contrôle de cette identité complète et de l'expiration d'origine. Deux occurrences du même arrêt restent distinctes ; une prévision et un statut contradictoires pour une même visite sont écartés. Ce tableau utilise le téléchargement et le cache du flux existant, sans appel amont supplémentaire. Une alerte générale de trafic, un historique ou la disparition d'une prévision n'annule jamais une visite à leur place.

La réponse contient `source: "idfm-gtfs"`, `fetchedAt`, `feedTimestamp`, `expiresAt` et `calls`. Chaque passage garde son code natif `journeyRef: "gtfs:IDFM:…"`, son `serviceDay`, son ordre et les références officielles ligne/arrêt. Les horaires planifiés ne sont calculés que lorsqu'un retard explicite accompagne le même événement. Aucune heure d'observation individuelle n'est fabriquée. Une course active peut inclure son dernier événement antérieur explicite (`isPriorAnchor: true`, au plus deux heures) pour interpoler une position estimée entre deux arrêts.

Le tableau additif `history` conserve les autres événements passés explicitement publiés pour une course encore active, jusqu'à six heures et dans son jour de service étendu à 48 h. Il reprend les mêmes identifiants, ordres et dates, avec `monitored: false`, sans ancre temps réel ni horodatage d'observation. Ces éléments servent aux anciennes lignes de la timeline et au parcours complet ; ils ne sont jamais des prévisions fraîches. Le tableau `calls` et son expiration restent inchangés pour les anciennes versions de l'app. Les bornes mémoire et les 4 Mio par réponse incluent l'historique. Le serveur ne reconstitue pas les arrêts absents du flux : certains RER/Transilien sont déjà partiels chez le producteur.

Le flux entier est téléchargé et indexé une fois par instance : requêtes regroupées, validité de collecte de 60 s, publication âgée de 120 s maximum, renouvellement après 45 s ou 15 s avant expiration. Une erreur conserve uniquement un résultat encore frais, avec son échéance originale. Les réponses par ligne bénéficient d'un cache CDN d'au plus 45 s, toujours écourté avant leur échéance. Les requêtes amont sont bornées à 8 s et 32 Mio ; la réponse à l'app est bornée à 4 Mio. Aucune archive GTFS statique n'est intégrée à l'app.

En mode direct, l'app construit la timeline avec l'identité native et les prévisions de cette source ; Cityway fournit les noms, coordonnées et tracés existants. Une source native exploitable évite d'attendre une identité horaire Cityway et ne déclenche pas les compléments à quota. Les favoris Cityway existants conservent leur association stricte ; les nouveaux favoris natifs enregistrent le code de course, son jour de service et les arrêts officiels. Une position sur la carte est estimée avec les prévisions fraîches, jamais annoncée comme GPS. Sans horaire planifié publié, aucun badge d'avance/retard n'est inventé.

Les [mesures de production et validations](../../DeploymentRecords/2026-09-28-idfm-bus-tracker/README.md) couvrent bus, métro, RER, Transilien et tramway.

## Contrat PRIM

`GET /api/idfm/realtime?mode=stop&stopRef=STIF:StopPoint:Q:22105:`

Les `STIF:StopArea:SP:…:` sont également acceptés. Un `lineRef` valide est facultatif en mode arrêt ; l'app filtre les passages de sa ligne. Ce filtre n'est envoyé ni à PRIM ni dans la clé de cache, afin de partager une seule réponse pour l'arrêt. Aucun identifiant Cityway n'est converti implicitement.

`GET /api/idfm/realtime?mode=line&lineRef=STIF:Line::C01742:`

Réponse 200 : `{ "fetchedAt": "ISO-8601", "expiresAt": "ISO-8601", "siri": { …réponse SIRI complète… } }`.

Les cibles amont de cet endpoint sont les endpoints PRIM `marketplace/stop-monitoring` et `marketplace/requete-ligne`, avec le header serveur `apiKey`. Les paramètres supplémentaires, doublons et références mal formées sont refusés. Les erreurs retournent un code 400/405/429/503 et un message générique ; ni diagnostic amont ni secret n'est propagé.

Validité mémoire maximale : 30 s par arrêt, 60 s par ligne ; renouvellement anticipé après 20 s / 45 s, requêtes identiques en vol regroupées. Les GET PRIM valides utilisent aussi le CDN partagé, jusqu’au prochain renouvellement et avec au moins 15 s de marge avant expiration. Aucun résultat expiré n'est servi après une erreur ou un épuisement du quota. L'app doit également vérifier les horodatages SIRI : un `fetchedAt` récent n'est pas la preuve que la donnée opérateur est récente.

Les headers `ratelimit-remaining` / `x-ratelimit-remaining-day` à zéro suspendent les nouveaux appels jusqu'au `ratelimit-reset`, exprimé en secondes restantes et borné à 24 h. Le dernier résultat 200 peut être relu seulement jusqu'à son expiration initiale. `Retry-After` secondes/date est borné de 1 s à 24 h. Une panne sans indication entraîne un recul de 5 s. Les requêtes amont sont limitées à 8 s et les réponses à 2 Mio (arrêt) / 4 Mio (ligne), y compris après sérialisation, sous la limite Vercel de 4,5 Mo.

## Complément Transit

`POST /api/idfm/transit`, corps JSON :

```json
{"routeId":"IDFM:C01680","stops":[{"ref":"STIF:StopPoint:Q:27889:","latitude":48.8851354,"longitude":2.3591949}]}
```

Maximum 100 références officielles Q/SP distinctes. Le serveur découvre la ligne par son code officiel avec `nearby_routes`, puis collecte les prévisions avec `stop_departures` sur `external.transitapp.com`. Plusieurs identifiants Transit du même arrêt sont conservés et répartis en lots de 100. Aucun filtre de mode : bus, métro, RER, Transilien et tram utilisent le même contrat. Les coordonnées servent uniquement à découvrir le référentiel ; les noms et la proximité ne prouvent jamais l'identité d'une ligne ou d'un arrêt.

La réponse contient `source: "transit"`, `fetchedAt`, `expiresAt` et `calls`. Seuls les passages marqués `is_real_time: true` sont transmis. La collecte expire sous 60 secondes ; aucun `sourceRecordedAt` n'est fabriqué, car Transit n'en fournit pas. Les métadonnées sont gardées 12 heures, les prévisions au plus 60 secondes (renouvellement dès 45 s), les requêtes identiques sont regroupées. Aucun horaire embarqué ni BDD. L'app conserve les courses déjà associées via PRIM ; Transit complète les autres par le code officiel commun de course obtenu auprès de Cityway, ou par rapprochement strict des horaires si ce code manque.

La clé fournie est limitée à **5 appels/minute et 1 500 appels/mois**. Un chargement sans cache peut nécessiter plusieurs appels. Le cache et le budget mémoire sont par instance Vercel ; ils ne garantissent pas un quota partagé global. `Retry-After` et les headers de quota suspendent les appels, sans prolonger les prévisions expirées. Cette offre ne suffit pas à garantir le temps réel à tous les utilisateurs d'une app publique : un quota fournisseur adapté reste nécessaire. Voir le [compte rendu Transit](../../DeploymentRecords/2026-09-27-idfm-api/transit-realtime.md).

## Limites de déploiement

Les garde-fous mémoire PRIM (8 appels simultanés, 60 appels/minute, cache de 64 entrées / 16 Mio) s'appliquent **par instance**. Ils ne garantissent pas le quota PRIM partagé de 1 000 appels/jour à travers plusieurs instances ou redémarrages. Le service n'utilise ni Redis ni table pour le compter. La limite globale / protection anti-abus doit être configurée sur la plateforme avant une ouverture publique importante, ou le quota PRIM adapté. Les erreurs et les réponses Transit POST restent `private, no-store`. Les GET PRIM et GTFS valides ont un cache CDN borné par leur collecte et leur échéance d’origine, sans `stale-if-error`. Le CDN réduit les duplications mais ne constitue pas un compteur global de quota. Le cache du flux GTFS est également par instance ; plusieurs démarrages Vercel peuvent donc télécharger le flux simultanément.

## Vérifications

```sh
npm ci
npm test
npm run typecheck
```

Les 84 tests PRIM/Transit/GTFS/alertes et la vérification TypeScript passent. Ces tests sont hors ligne : aucune clé ni consommation du quota n'est requise. Ils couvrent notamment l'expiration d'origine, le regroupement des téléchargements, les limites de taille, les événements explicites, les cinq modes, l'unique ancre antérieure et la séparation de l'historique hors temps réel. Le déploiement et le paramétrage des secrets ont été réalisés après autorisation.

Le [premier compte rendu du 28 septembre](../../DeploymentRecords/2026-09-28-idfm-loading/README.md) décrit les optimisations PRIM/Transit antérieures. Le [compte rendu Bus Tracker](../../DeploymentRecords/2026-09-28-idfm-bus-tracker/README.md) décrit le choix ultérieur du flux principal, expressément demandé par l'utilisateur.

### Info trafic IDFM (8 octobre 2026)

`GET /api/idfm/alerts` expose les alertes du flux public
`http://gtfsidfm.clarifygdps.com/gtfs-rt-alerts-idfm` (pont Jouca depuis les
messages Info Trafic IDFM). Ce n'est pas une connexion directe PRIM et aucune
clé PRIM n'est envoyée au fournisseur public. Les identifiants de ligne et
sélecteurs sont conservés ; une alerte générale n'annule jamais automatiquement
une course ou une visite d'arrêt dans l'app.

Le téléchargement est partagé entre lignes et requêtes concurrentes d'une
instance (120 secondes), avec cache CDN du même snapshot. Limites : 8 Mio
amont, 4 Mio JSON, timeout 8 secondes et pause après échec. Une publication de
plus de 10 minutes est rejetée, un snapshot expire après au plus 2 minutes et
aucune copie expirée n'est renvoyée lors d'une panne. Les périodes multiples
restent séparées pour ne pas transformer une interruption en soirée en alerte
active toute la journée. Les alertes arrivées à échéance sont retirées.

Les horaires statiques restent sur le VPS ; ce petit endpoint rejoint le proxy
IDFM temps réel existant. Le cache réduit les téléchargements du fournisseur,
mais les requêtes et octets servis aux utilisateurs ne sont pas gratuits ni
indépendants du nombre d'utilisateurs.
