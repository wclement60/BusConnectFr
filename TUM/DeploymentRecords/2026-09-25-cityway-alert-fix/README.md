# Alertes A2 : seuil d'un arrêt — 25 septembre 2026

## État constaté et périmètre

L'audit distant en lecture seule du parent confirme le worker historique `notify-bus-approaching` actif en version 43 et son cron minute. Les RPC du nouveau moteur et les reçus de livraison sont absents. Le précédent hotfix a seulement ajouté `favorite_trips.alert_preferences`. Le compte du simulateur a aussi l'option globale `notify_bus_approaching` désactivée et CONNECT+ inactif. Ces règles, les comptes et les autorisations ne sont pas modifiés par ce correctif.

Le worker historique utilise un seuil fixe de trois arrêts et ne traite pas Server R Cityway. En outre, le nouveau worker local restait incomplet : il utilisait exclusivement le VJourney du mapping daté, ne produisait aucune progression Cityway, et exigeait une correspondance d'arrêts pour ses prévisions. Sur A2, la course GTFS `2655` était reliée au VJ absent `125793805`, alors que le favori et la grille publiée utilisent `126785654`.

La première révision de cinq fichiers a été intégrée localement ; le complément catalogue est préparé pour une seconde copie contrôlée. Aucune migration, fonction Edge, tâche planifiée ou préférence n'a été appliquée en production. Les tests utilisent uniquement des données de transport publiques et des appareils fictifs ; aucun push réel n'a été envoyé.

## Correction préparée

Le préflight de la ligne réelle montre aussi `cityway_vj_trip_map.cityway_line_id=NULL` et aucune ligne correspondante dans `cityway_route_map`. Le catalogue public confirme `TOHM → opérateur 17`, réseau Cityway `67`, ligne `A2 → 76551`. L'agence a une base Cityway explicite et `network_type=NULL`. Ces identifiants ne sont pas codés en dur dans le worker.

- Le numéro Cityway est résolu par le mapping daté, puis `cityway_route_map` exact réseau/route, puis le catalogue officiel `GetOperators` et `GetLines` limité à l'opérateur exact et/ou au code réseau configuré. `Number` ou `Code` doit correspondre exactement au numéro de ligne enregistré et désigner un seul identifiant ; les doublons, collisions et lignes d'un autre réseau sont refusés. Cette résolution de ligne ne dispense jamais de vérifier les deux passages de la course.
- Un code réseau numérique seul n'autorise pas le repli sur Cityway : il faut un mapping daté, un type Cityway ou une base HTTPS Cityway explicitement configurée avec ce code. Un réseau Instant System ou inconnu sans ces preuves n'interroge pas le catalogue par défaut.
- Les correspondances réseau/route sont lues par lots puis conservées cinq minutes (maximum 5 000 clés). Le catalogue utilise un cache de cinq minutes (maximum 256 URL), avec mutualisation des requêtes simultanées. Aucun accès SQL par utilisateur ni écriture de correspondance n'est ajouté ; aucune lecture d'arrêts n'a lieu si aucune ligne n'est résolue.

- Une grille REST `Schedules/Line`, avec `realTime=true`, est partagée par ligne/jour/sens. Ses deux passages théoriques vérifient la course du favori avant d'accepter une identité datée, enregistrée ou une correspondance unique. Un numéro périmé, une branche sans l'arrivée ou une correspondance ambiguë ne sont pas acceptés.
- Les prévisions `realDateTime` explicites deviennent des observations indépendantes, avec leur propre date de récupération. Sans mapping d'arrêts, le code opérateur ou le nom et l'heure exacte permettent d'identifier le passage. Aucun horaire théorique ne devient une prévision.
- Le prochain arrêt Server R est reconnu dans la grille de cette course. Le rang restant est lié au segment enregistré, avec un arrêt supplémentaire en transit. Un ordre Cityway n'est jamais comparé directement à une séquence GTFS. Le seuil minutes OU arrêts s'applique, y compris un arrêt lorsque l'ETA dépasse le seuil de minutes.
- Deux utilisateurs partageant le départ avec des arrivées différentes gardent des prévisions et des suppressions séparées. Une arrivée supprimée n'affecte que le segment concerné. Un départ déjà dépassé selon une observation fraîche empêche une ancienne ETA REST de déclencher une approche.
- Une heure théorique SDH d'un autre jour est rejetée, même si numéro d'arrêt et ordre coïncident. Le GPS conducteur garde la priorité pour la position et la progression, tout en conservant les prévisions explicites et fraîches de l'opérateur. Il ne rafraîchit jamais leurs horodatages.
- Une erreur REST sur un sens reste isolée ; les favoris des autres sens/lignes/jours continuent. Les prévisions REST restent disponibles si la connexion SignalR échoue.

Aucune migration supplémentaire n'est nécessaire pour ce patch : le nouveau RPC prévu renvoie déjà les champs du favori utilisés. Les deux migrations complètes du déploiement initial, le secret d'invocation, le cron sécurisé et les trois fonctions Edge du guide principal restent toutefois des prérequis de mise en service. Le patch ne les active pas.

## Vérifications

Overlay temporaire de tous les fichiers canoniques `../supabase/functions` et `../supabase/tests`, recouvert par `prepared/` :

```sh
node --test /private/tmp/tum-cityway-alert-integration/tests/*.test.mjs
```

Résultat final : **147 tests passent, 0 échec**. La politique/adaptateurs comprend 32 tests ; le worker en comprend 12. Le cas complet vérifie trois comptes, une lecture REST par sens utile, une souscription partagée et trois livraisons simulées. Aucun chargement du motif GTFS n'est nécessaire pour la progression Cityway. Sont aussi couverts : annulation, arrêt dépassé, jour/sens erroné, boucle ambiguë, grilles périmées, heure sans prévision, opposition de sens en échec et priorité GPS conducteur.

Le complément catalogue couvre le cas A2 avec ligne quotidienne NULL et route_map vide, le mapping exact de route, les correspondances absentes/ambiguës/hors réseau, les fournisseurs sans namespace Cityway, l'unicité numéro/code, le cache chaud et les lectures concurrentes partagées. Les fixtures GetOperators/GetLines sont réduites aux champs publics utiles des réponses réelles du 25 septembre. Une relecture indépendante a aussi validé douze vérifications de catalogue.

Les tests n'ont pas été exécutés contre APNs/FCM ou la base distante. La compilation/typecheck Deno n'est pas disponible dans cet environnement ; les sources TypeScript sont exécutées hors ligne après suppression des annotations par Node.

## Copie locale et mise en service séparée

`manifest.json` décrit la livraison finale des cinq fichiers depuis leur état initial ; `manifest-before-catalog.json` archive les empreintes de la première intégration. `line-catalog-manifest.json` décrit ces mêmes cinq fichiers avec les empreintes canoniques rebasées après cette première intégration ; seuls quatre changent lors du complément catalogue. `favoriteTripAlerts.ts` reste identique à la première révision.

Le parent compare les empreintes rebasées avant la seconde copie dans `../supabase`, sauvegarde les quatre originaux dans `backend-before-catalog/`, puis vérifie les empreintes finales. `backend-before/` conserve l'état antérieur à la première intégration. Le guide canonique `../supabase/TRIP_TRACKING_ROLLOUT.md` a été mis à jour séparément par le parent et n'est pas remplacé par cet overlay. Cet agent n'a pas modifié les fichiers canoniques.

La mise en production suit ensuite `../supabase/TRIP_TRACKING_ROLLOUT.md`, avec une décision explicite sur l'accès CONNECT+ et le compte volontaire de vérification. Aucun opt-out n'est contourné et les droits restent inchangés tant que cette décision n'est pas donnée.

## Limites conservées

Les candidats restent filtrés par le calendrier GTFS exact et l'option globale avec CONNECT+. Un ancien favori conservant uniquement des identifiants Cityway bruts sans course/arrêt GTFS valide est exclu avant le worker ; ce patch ne crée pas un calendrier de remplacement. Une ligne Cityway sans mapping fiable ni correspondance exacte et unique dans le catalogue officiel de son réseau ne peut pas être interrogée arbitrairement. Une grille incomplète, une ambiguïté ou une date non prouvée entraînent l'abstention.

Le cron tourne une fois par minute. Il peut manquer un seuil d'un arrêt si le véhicule traverse entièrement cette fenêtre entre deux exécutions ; un compteur actualisé instantanément dans l'app ne garantit donc pas un push au même instant. Aucune géolocalisation approximative ni notification après le départ n'est ajoutée pour masquer cette limite.

## Intégration locale finale

Les cinq fichiers ont été intégrés dans le dossier Supabase canonique du dépôt parent, après vérification des empreintes avant et après copie. Les deux étapes sont sauvegardées dans `backend-before/` et `backend-before-catalog/`. Les 147 tests ont ensuite été exécutés sur ces fichiers canoniques : 147 réussis, aucun échec. Le guide `TRIP_TRACKING_ROLLOUT.md` a été actualisé. Aucun déploiement ni envoi réel ne résulte de cette intégration.
