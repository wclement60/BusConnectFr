# Service GTFS Bus Connect

Le service télécharge les GTFS officiels, prépare des instantanés SQLite et expose une API HTTPS. Les horaires des réseaux activés viennent de cette API ; Supabase conserve les comptes, favoris, consignes manuelles et notifications.

- API VPS : https://gtfs.busconnect.fr
- Administration : https://www.busconnect.fr/admin/gtfs-auto-update
- Registre public : `GET /v1/networks`
- Clients iOS : `../../Core/GTFS/GTFSPrototypeClient.swift`, `GTFSAppDataService.swift`, `GTFSNetworkRegistry.swift`.

## Ajouter ou migrer un réseau

1. Dans l’administration, utiliser l’identifiant réseau existant pour une migration. Créer un identifiant distinct pour un nouveau réseau.
2. Renseigner son nom, l’URL HTTPS du ZIP et, si nécessaire, les identifiants des agences à conserver. Une sélection vide conserve toutes les agences.
3. Lancer l’import et vérifier son résultat, les compteurs et la période couverte.
4. Activer le réseau après un import valide, puis régler la vérification automatique à 1, 6, 12 ou 24 heures.

Un changement de source ou d’agences désactive la publication jusqu’à un nouvel import compatible et une réactivation explicite. Les identifiants de lignes, courses et arrêts du producteur sont conservés sans renommage.

`managedNetworkIds` mémorise les réseaux ayant déjà été activés. Même désactivés ensuite, les clients ne doivent jamais reprendre leurs anciens horaires SQL. Une indisponibilité du registre pour un réseau inconnu produit une erreur, plutôt qu’une décision de source incertaine.

L’admin crée seulement les métadonnées minimales des nouveaux réseaux dans Supabase ; logos, réglages temps réel et personnalisations existantes restent conservés. Les éditions directes de l’ancien catalogue SQL sont bloquées pour les réseaux publiés. Ajouter une course hors GTFS ou modifier les villes/libellés du catalogue publié exige encore un mécanisme de personnalisation dédié.

## Applications et compatibilité

La source publiée `https://gtfs.busconnect.fr` est configurée en Debug **et en Release** dans `Core/Config.swift`, partagé par l’app et le widget : lignes, directions, horaires d’arrêt, timeline, favoris, cartes, itinéraires et catalogues administratifs. Le registre est actualisé à l’ouverture/retour au premier plan puis toutes les cinq minutes pendant l’activité de l’app. Une nouvelle version invalide les caches concernés ; chaque requête conserve une version explicite pour éviter de mélanger deux imports.

Les annulations, retards, suppressions d’arrêts et changements exceptionnels de départ/terminus restent des consignes séparées dans Supabase. Leur identité associe le réseau, le `trip_id` brut et le jour de service. Elles ne suppriment pas physiquement une course du GTFS. Les favoris conservent également leurs identifiants. Si le producteur change ses identifiants, aucune correspondance approximative n’est inventée : le favori ou la consigne peut devenir indisponible et doit être corrigé.

Les fonctions de notifications adaptées et leurs migrations sont dans `../../../supabase/`. Elles résolvent le contexte des réseaux publiés via le même registre/API et conservent préférences et déduplication. Les tests utilisent des fixtures ; ils n’envoient pas de notifications aux utilisateurs.

**La compilation iOS/widget, le test complet de l’adaptateur Swift contre l’API publiée et via l’ancienne URL, puis l’installation et le lancement dans le simulateur ont réussi. La vérification visuelle du simulateur n’a pas pu être réalisée : l’outil de contrôle a expiré. Aucune publication App Store n’a été faite et Android publiée conserve sa source actuelle.** Les anciennes applications gardent leur URL embarquée ; les lectures de l’ancienne API Vercel sont désormais redirigées vers le VPS en HTTP 307, paramètres conservés. Les anciennes tables et planifications d’import Supabase sont conservées jusqu’à la migration des applications encore utilisées. Ce déploiement ne garantit pas à lui seul une baisse immédiate de toute la consommation Supabase.

## VPS en service et état de validation

`https://gtfs.busconnect.fr` dessert le VPS `64.31.63.76`, sous Ubuntu 24.04.3, Node.js 24.21 et Caddy 2.11.7. `npm run start:vps` fournit une entrée HTTP persistante avec les mêmes contrats publics et administratifs. Les instantanés et métadonnées sont stockés sur le VPS ; les imports tournent dans un processus séparé. Cette variante n’utilise ni Blob ni le Runtime Cache de Vercel pour les horaires. Le site d’administration reste sur Vercel et son déploiement `dpl_xoGqBRhkuGnWWzEj36FR2gapA3SG` utilise l’API VPS.

La release **`20261006-query-isolation` est déployée**. Après les 148 tests initiaux, la suite complète compte **174 tests réussis** sur Mac (4,6 secondes) et sur le VPS (32,9 secondes). STAR utilise la version `a9b2370796b50cce846a3fdce3fbbbd83870bcbab02cfcc8aee5877c8efe6511`, avec 151 lignes et une vérification automatique conservée à six heures. TBM a été importé en 158 secondes puis activé : version `87740a6c3794739c891658dfb512d831dba1be1f8ea2e1aa5079354e6b2f18c4`, 202 lignes et 2 976 382 passages, vérification automatique toutes les 24 heures, également confirmée visuellement dans l’admin. Après le contrôle manuel, sa prochaine échéance constatée était le 7 octobre 2026 à 15:40:53.403 UTC. Le pic mémoire mesuré pour le groupe du service est de 1 342 439 424 octets.

Une recherche d’itinéraire coûteuse avait mis en évidence le blocage du processus HTTP par du calcul synchrone. La release déployée utilise désormais un processus persistant réservé aux lectures SQLite, avec délai de cinq secondes et heap de 256 Mio, ainsi qu’un budget de recherche de deux secondes (3,5 secondes pour IDFM). Les candidats sont conservés par arrêt et trajet entrant ; les recherches n’entretiennent plus de candidats inutilisés au dernier niveau.

Le contrôle STAR après correction a réussi 200 lectures, avec 20 requêtes simultanées observées : P95 de 69,67 ms et maximum de 153,96 ms sur cache chaud. Les lectures de préparation ont atteint 1 534,56 ms. Ce contrôle ne valide pas 1 500 utilisateurs simultanés. Huit lectures publiques TBM ont également réussi, dont un itinéraire en 767 ms ; la première lecture des lignes, avec chargement du snapshot, a pris 3 965 ms. `GTFS_SERVICE_URL` des fonctions de notification Supabase pointe vers le VPS, vérifié par comparaison de condensats ; les cinq fonctions existantes lisent cette variable, sans redéploiement ni push supplémentaire. Le planning STAR de l’ancien moteur Vercel a été désactivé ; ses données restent intactes.

Un nouveau téléchargement de la source TBM sur la dernière release a confirmé son contenu inchangé en 1,945 seconde, sans changer la version publiée. Pendant cette vérification, cinq lectures STAR ont répondu en 10 à 27 ms et cinq appels `/health` en 10 à 21 ms, tous en HTTP 200. Ce résultat couvre une vérification réelle de source inchangée ; il ne mesure pas une reconstruction complète simultanée aux consultations.

Les limites VPS sont de **1 Gio par snapshot, 64 Mio par ZIP et 4 Gio de cache de lecture sur disque**. Le cache de réponses reste local, borné à 32 Mio/512 entrées ; les lectures d’autorisation consultent les métadonnées SQLite locales. La source et les redirections de téléchargement conservent les contrôles HTTPS/DNS publics. Les imports sont sérialisés, exigent huit Gio libres et gardent la dernière publication valide en cas d’échec. L’ordonnanceur intégré vérifie les échéances chaque minute ; la rétention conserve la version courante, les deux dernières versions et celles de moins de sept jours. Voir [l’installation et l’exploitation du VPS](deploy/vps/README.md) et [le compte rendu de validation](../../DeploymentRecords/2026-10-06-vps-production/validation.json).

## Ancien hébergement Vercel et compatibilité

L’alias `https://busconnect-gtfs.vercel.app` utilise désormais le déploiement Vercel de production READY `dpl_5MknqycVyt4w8X4m2ZrJsUxxJDnB` (`busconnect-gtfs-ltqtt4o91-busconnect.vercel.app`). Les chemins `/v1/:path*` et `/health` redirigent vers le VPS en HTTP 307, en conservant les paramètres de requête ; le cron Vercel est retiré. Le contrôle de compatibilité et le test complet Swift via cette ancienne URL ont réussi. Les données historiques restent intactes.

Les paragraphes suivants décrivent **le fonctionnement historique de cet ancien moteur avant la redirection**. Ces transferts Blob, caches régionaux et limites de Functions ne décrivent pas le fonctionnement de l’API VPS ni les lectures publiques désormais redirigées.

Vercel Blob privé stocke les configurations dans `gtfs/admin/networks.json` et les versions sous `gtfs/<networkId>/`. L’état de publication/import est modifié conditionnellement avec son ETag. Les instantanés et manifestes sont immuables ; un import échoué garde la dernière publication valide.

Le Cron Vercel vérifie les échéances **chaque minute** et lance au plus un import dû. Un verrou distribué global sérialise les imports. La source et chaque redirection HTTPS passent un contrôle des adresses publiques avec résolution DNS épinglée. Les secrets d’administration restent côté serveur.

La lecture et l’import utilisent des Functions distinctes. Une instance de lecture garde plusieurs instantanés SQLite dans un cache LRU borné à **400 Mio et 32 fichiers**, en vérifiant chaque identité, taille et SHA-256. Un téléchargement réserve son espace et évince les instantanés les moins récemment utilisés avant de commencer ; deux téléchargements ne peuvent pas dépasser simultanément ce budget. Le passage entre plusieurs petits réseaux ne retélécharge donc plus systématiquement leurs fichiers.

Les réponses GTFS immuables bénéficient d’un cache mémoire de **32 Mio/512 entrées** et du [Runtime Cache régional Vercel](https://vercel.com/docs/functions/functions-api-reference/vercel-functions-package#getcache), déjà fourni par la dépendance `@vercel/functions`. Seules les réponses réussies de moins de 1 Mio sont stockées, pour 24 heures, avec une clé intégrant réseau, version, SHA-256 SQLite et paramètres. Les appels simultanés identiques partagent le calcul. Une panne ou une réponse invalide du cache revient à SQLite ; un résultat d’erreur n’est jamais mémorisé. Les villes, correspondances et recherches peuvent ainsi être réutilisées entre utilisateurs et instances sans télécharger SQLite à chaque démarrage à froid. Une nouvelle forme de réponse impose d’incrémenter `RESPONSE_CACHE_NAMESPACE`.

**Chaque consultation d’horaires, même servie depuis le cache, vérifie encore le registre et l’état de publication directement dans Blob** : normalement deux petites lectures au lieu des cinq précédentes, avec une nouvelle vérification si la requête attend derrière un téléchargement. La désactivation et les changements de source/agences restent prioritaires. Les réponses HTTP utilisent toujours `no-store` pour empêcher un cache CDN de contourner ces contrôles. Les comptes, favoris, temps réel, consignes manuelles, ETags et verrous d’administration ne passent jamais dans ce cache.

Le catalogue `/v1/networks` relit toujours le registre, puis peut réutiliser ses résumés d’import pendant **15 secondes maximum** entre instances ; une modification de configuration change immédiatement la clé. Ce délai commence au début du chargement des états, réalisé par groupes de huit lectures simultanées, et n’est jamais prolongé par un chargement lent ni par une autre instance. Cela ramène une consultation répétée du catalogue à une lecture de métadonnées, quel que soit le nombre de réseaux. Seule la découverte d’une nouvelle publication à configuration identique peut attendre ces 15 secondes ; les accès aux horaires et à l’admin restent vérifiés directement. Le Cron réutilise sa lecture du registre pendant une même vérification, sans modifier sa fréquence ni la fraîcheur des verrous.

Les nouveaux imports ajoutent `stopBounds` au manifeste. `/stop-bounds` peut ainsi donner les limites géographiques du réseau sans télécharger SQLite, après validation du nombre d’arrêts, des coordonnées et de l’activation. Les versions existantes sans ce champ, et toute métadonnée invalide, utilisent automatiquement le calcul SQLite vérifié ; aucun réimport forcé n’est nécessaire.

À froid et sans réponse partagée disponible, STAR nécessite toujours environ 220 Mio transférés depuis Blob vers la Function. Les caches réduisent les lectures, le calcul et les téléchargements ; les requêtes Vercel, accès Runtime Cache, transferts et rétention des versions restent à surveiller. Ces optimisations ne constituent pas une garantie de coût fixe avec davantage d’utilisateurs.

Limites de cette variante Vercel : ZIP 64 Mio, SQLite 300 Mio, import 800 secondes, réponse publique 4 Mio. Les flux `frequencies.txt` non vides ne sont pas pris en charge, y compris sur le VPS. Un flux trop volumineux est refusé sans remplacer la version active. Le filtrage d’agences réduit l’instantané mais nécessite toujours le téléchargement du ZIP complet. Aucun nettoyage automatique des anciennes versions/orphelins Blob n’est installé ; la rétention du VPS est distincte.

STAR publié le 5 octobre 2026 : version `97fe4326f14f9a3b2a25bf228763461eaacdfc79b5edbc01a8e95f5839f8f43f`, 151 lignes, 1 802 arrêts, 70 136 courses, 1 556 368 passages, période du 30 septembre au 18 octobre. L’import mesuré a pris environ 53 secondes ; ce résultat ne prédit pas les futurs imports. Consulter le manifeste et l’administration pour l’état actuel.

## Contrat HTTP public

`GET /v1/networks` retourne `schemaVersion`, `networks` (activés et prêts), `managedNetworkIds`, `networkStatuses` et `limits`.

Les ressources suivantes sont préfixées par `/v1/networks/<networkId>` :

- `/manifest` : version, fuseau, compteurs, période.
- `/routes`, `/agencies`, `/stops?query=…` : catalogues paginés.
- `/stop-search?query=…&mode=map|name` : suggestions avec coordonnées, insensibles aux accents et à la casse, classées par nom exact/préfixe puis nom/identifiant. `map` cherche tous les mots dans nom/code/description ; `name` cherche une expression dans le nom des quais (`location_type` nul ou zéro). Requête de 256 unités UTF-16 maximum, `limit` limité à 200, pagination `offset`/`hasMore`. L’iOS prend une page de suggestions ; cette réponse n’est pas un catalogue exhaustif. Les identifiants et descriptions restent intacts, et les itinéraires résolvent toujours le groupe complet d’arrêts avant de calculer un trajet.
- `/stop-bounds` : nombre, bornes et centroïde arithmétique des arrêts ayant latitude et longitude, tous types d’arrêts inclus ; zéro/nulls pour un réseau sans coordonnées. Ces métadonnées permettent aux cartes d’éviter de télécharger les catalogues des réseaux éloignés.
- `/route?route_id=…` : identité exacte d’une ligne.
- `/directions?route_id=…`, `/route-stops?route_id=…`, `/route-shapes?route_id=…`.
- `/stop-routes?stop_id=…`, `/route-shape-index`, `/stop-route-index`, `/shapes`.
- `/stop-routes-batch?stop_id=…&stop_id=…` : correspondances de jusqu’à 100 identifiants d’arrêts par requête, sans fusionner les lignes d’agences différentes.
- `/trips?route_id=…&service_date=YYYY-MM-DD&direction_id=0`.
- `/trip?trip_id=…`, `/shape?shape_id=…` : détail exact et géométrie.
- `/trip-service?trip_id=…&service_date=YYYY-MM-DD` : circulation à cette date ; 404 si course absente.
- `/trip-calendar?trip_id=…` : calendrier et exceptions paginées.
- `/departures?stop_id=…&service_date=YYYY-MM-DD&from=HH:MM:SS`.
- `/itineraries?origin_stop_id=…&destination_stop_id=…&service_date=YYYY-MM-DD&from=HH:MM:SS&max_transfers=0..2&limit=1..20`.

Passer les identifiants en paramètres de requête encodés. Les listes utilisent `limit` (100 par défaut, 1000 maximum), `offset` et `hasMore`. Transmettre `version` à chaque page et requête associée. Une version inconnue renvoie 404 ; des données indisponibles renvoient 503. Toute lecture d’un réseau désactivé est refusée, même avec une ancienne version.

`service_date` est le jour de service du réseau : `25:10:00` du lundi désigne 01:10 le mardi, avec l’identité de service du lundi. Les calendriers/exceptions et changements d’heure sont traités par les clients. Les horaires intermédiaires absents restent `null` ; aucune interpolation n’est inventée.

Les itinéraires acceptent jusqu’à 40 arrêts d’origine et de destination (paramètres répétés). Leur fenêtre est de six heures ; les correspondances utilisent `transfers.txt` ou 120 secondes au même arrêt, sans marche géographique inventée. Le code borne la recherche à 200 000 événements, 400 000 expansions et deux secondes de calcul contrôlé (3,5 secondes pour IDFM) ; les dépassements renvoient 422 `search_too_large`. Le processus de lecture VPS impose en plus une échéance de cinq secondes, qui produit 503 `query_timeout` et remplace le processus bloqué. Les égalités d’arrivée restent examinées pour conserver le classement par nombre de trajets, premier départ et identifiants exacts. Les clients appliquent ensuite les consignes manuelles autorisées.

## Contrat d’administration

### Profil régional IDFM sur le VPS

L’option opérateur `GTFS_IDFM_IMPORT_PROFILE=large-v1` réserve à `IDFM` un ZIP de 256 Mio maximum, une base de 3 Gio et 45 minutes d’import. Le heap reste à 512 Mio. Les 63 agences de la source officielle restent dans un seul réseau logique, avec `agencyIds: []`. La politique versionnée `idfm-flex-windows-v1` conserve les courses avec plages de réservation dans des tables d’audit et les exclut intégralement des horaires fixes ; elle n’invente pas d’heures de départ.

Les nouvelles versions iOS demandent `/v1/networks?idfm_static=1`. Le catalogue ordinaire conserve la compatibilité des anciens clients IDFM. L’app utilise alors les horaires du VPS et les prévisions GTFS-RT exactes ; le secours PRIM/Transit et les favoris Cityway numériques ne disposent pas tous d’une correspondance vérifiée.

La rétention IDFM protège la version courante, les deux dernières versions et toute version de moins de deux jours ; ce n’est pas un plafond de deux fichiers. Les autres réseaux conservent sept jours. L’admission d’un import garde trois bases maximales, une marge de 1 Gio et la croissance restante du cache disque. Seules les copies complètes et vérifiées donnent un crédit d’espace déjà occupé, avec contrôle de révision autour de `statfs`.

Pour IDFM, les lecteurs VPS créent des liens physiques vers la base immuable vérifiée. Le premier contrôle de hash se fait hors de la file SQL commune ; les imports quotidiens alimentent déjà la preuve locale. L’éviction d’un lecteur ne déclenche donc pas une nouvelle copie de près de 3 Gio. Le repli vers une copie reste vérifié lorsque les liens physiques sont indisponibles. Voir le [compte rendu IDFM](../../DeploymentRecords/2026-10-07-idfm-static/status.md) pour les versions publiées et les mesures réelles.

Routes protégées par le jeton serveur `GTFS_ADMIN_TOKEN` :

- `GET /admin/networks` : configuration et état détaillé.
- `POST /admin/networks` : `{networkId,name,sourceUrl,agencyIds?}` ; crée désactivé.
- `PUT /admin/network?network_id=ID` : `{name,sourceUrl,agencyIds,enabled}` ; 409 `import_required` si activation impossible.
- `GET /admin/status?network_id=ID`.
- `POST /admin/import?network_id=ID` avec `{}`.
- `PUT /admin/schedule?network_id=ID` avec `{enabled,intervalMinutes}`.

Sur le VPS, l’ordonnanceur appelle directement le gestionnaire d’import : aucun appel Vercel Cron n’est nécessaire. L’endpoint optionnel `GET /admin/cron` utilise `GTFS_CRON_TOKEN`, ou `CRON_SECRET` en compatibilité. L’ancien déploiement Vercel utilise `CRON_SECRET`. Les identifiants réseau suivent `[A-Za-z0-9][A-Za-z0-9_-]{0,79}`. Les URLs source nécessitent HTTPS public sur le port 443, sans identifiants intégrés. Le site utilise `GTFS_SERVICE_URL` et `GTFS_ADMIN_TOKEN` côté serveur ; le navigateur et l’app ne reçoivent jamais ce jeton.

## Développement et tests

Node.js 24 ; Python 3 pour les ZIP de test et les exécutables Swift.

```sh
npm ci
npm test
npm run import:star
npm start
```

Le prototype local écoute `127.0.0.1:8787` et sa page `/test` n’est publiée ni sur le VPS ni sur Vercel. Les fichiers locaux sont dans `data/<networkId>`, ignorés par Git. Un verrou local empêche deux importeurs ; après arrêt brutal, vérifier que le propriétaire n’est plus actif avant de retirer son verrou.

En Debug, `BUSCONNECT_GTFS_URL` peut sélectionner un serveur de développement ; `BUSCONNECT_GTFS_ENABLED=0` désactive ce branchement. Release ignore ces variables et utilise l’API publiée.

```sh
python3 ../../Tests/run_gtfs_prototype_client_tests.py
python3 ../../Tests/run_gtfs_app_data_service_tests.py
python3 ../../Tests/run_gtfs_geography_tests.py
python3 ../../Tests/run_gtfs_admin_catalogue_tests.py
python3 ../../Tests/run_gtfs_stop_schedule_tests.py
python3 ../../Tests/run_gtfs_widget_schedule_tests.py
python3 ../../Tests/run_gtfs_screen_source_tests.py
python3 ../../Tests/run_gtfs_exceptional_tests.py
python3 ../../Tests/run_gtfs_deployment_smoke.py --base https://gtfs.busconnect.fr
```

Les tests couvrent versions, pagination, erreurs, agences, identifiants bruts, passages après minuit, fuseaux, favoris et consignes manuelles. Le smoke test utilise l’API publique en lecture seule. Les preuves de déploiement et de migration sont dans `../../DeploymentRecords/`.
