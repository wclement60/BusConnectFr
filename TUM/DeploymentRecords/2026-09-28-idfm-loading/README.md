# Chargement temps réel IDFM — 28 septembre 2026

## Changements livrés

- PRIM est préchargé pendant la grille Cityway. Un complément Transit commence au bout de 750 ms si PRIM ne fournit pas encore la course ; une réponse PRIM déjà suffisante évite ce complément.
- Publication progressive des prévisions dans la timeline et par ligne de favoris, sans attendre le fournisseur ou le réseau le plus lent. Les changements de direction/course réveillent immédiatement la recherche.
- Une réponse partielle ne remplace pas la prévision encore fraîche de la course sélectionnée ; une nouvelle prévision associée ou une suppression explicite prend la priorité.
- Validité indépendante de chaque prévision après fusion, sans prolonger les dates de collecte ou d'expiration originales.
- Actualisation anticipée et cache encore frais conservé pendant une erreur transitoire. Un HTTP 503 Transit ne bloque plus les autres requêtes de l'app ; le 429 garde sa portée globale.
- Serveur PRIM : renouvellement à 45 secondes par ligne / 20 secondes par arrêt, avec CDN partagé borné par les horodatages. Transit : renouvellement à 45 secondes ; validité maximale inchangée de 60 secondes.
- Aucun changement de la BDD, des identités de favoris, de l'interface ou des autres fournisseurs Cityway.

## Déploiement dédié

- Projet : `busconnect/bus-connect-idfm-api`.
- Production : https://bus-connect-idfm-api.vercel.app
- Déploiement : `dpl_8Z6Qya9RRfhu8Ype7GNDoqWY8bdj` (READY).
- Vérification réelle bus 35 : premier GET 200 / 0,459 s / CDN MISS ; second GET 200 / 0,225 s / CDN HIT, mêmes fetchedAt/expiresAt. Ces mesures portent sur le proxy, pas sur l'ouverture complète d'un écran.
- Aucun secret ajouté à l'app ou aux fichiers suivis.

## Recherche Bus Tracker

Sources lues, sans copier leur code :

- https://github.com/kevinbioj/bus-tracker-2/blob/2190186084a8cdffd77f31af260321e1ab2b94a6/providers/gtfs/configurations/region-idf.mjs
- https://github.com/kevinbioj/bus-tracker-2/blob/2190186084a8cdffd77f31af260321e1ab2b94a6/libraries/contracts/src/vehicle-journeys.ts
- https://github.com/Jouca/IDFM_GTFS-RT/blob/ec03f2d89812554335555c2b4061ed49417c0105/src/main/java/org/jouca/idfm_gtfs_rt/generator/TripUpdateGenerator.java

Bus Tracker collecte un flux GTFS-RT global toutes les 60 secondes, puis agrège et publie via Redis. Il affiche également des courses théoriques. Le producteur Jouca propose son flux publiquement, mais il peut remplacer Expected par Aimed + retard, reconstruire des courses à partir d'anciens retards et déduire des suppressions en cas d'absence. Le flux omet les horodatages individuels permettant de distinguer ces cas. Son endpoint documenté getEntities a répondu HTTP 500 lors du contrôle.

Ce flux n'a donc pas été branché comme source d'horaires opérateur authentiques. L'app garde les prévisions PRIM/Transit contrôlées et l'absence d'icône sans prévision fraîche associée à la course. Les limitations de couverture des opérateurs et les quotas des clés subsistent ; les caches d'instance Vercel ne constituent pas une limite globale de consommation.

## Validation

- Serveur : 45 tests + TypeScript.
- PRIM : 88 vérifications ; Transit/pipeline : 79 vérifications dans deux fuseaux horaires.
- Pipeline : publication Transit avant fin d'un PRIM lent, absence d'appel Transit si PRIM suffit, annulation sans publication tardive, expiration indépendante des deux sources.
- Favoris/widget : 86 vérifications × deux fuseaux ; interface : 132 × deux fuseaux ; mouvement : 54 × deux fuseaux ; icônes : 34.
- Compilation Debug simulateur app + widget : réussie.
- Aucun simulateur démarré lors de la vérification finale ; pas de nouvelle installation annoncée.

## Limites vérifiées

Une tentative de rapprochement des heures GTFS publiées par Jouca avec les prévisions PRIM à la seconde n'a pas établi un pont fiable : aucun candidat bus 35 sur deux arrêts, et un candidat métro 2 présentant onze événements contradictoires. Ce rapprochement n'a donc pas été ajouté au code.

Les premières données de favoris sont publiées immédiatement, mais leur prochain cycle reste celui du moniteur existant (attente du lot complet puis 30 secondes). La timeline possède son propre renouvellement anticipé.
