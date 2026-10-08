# Favoris : suivi et alertes par trajet

Livraison préparée et testée localement. Le 25 septembre 2026, après le signalement d'une erreur d'enregistrement, un correctif minimal a ajouté uniquement `favorite_trips.alert_preferences` (JSONB nullable) au projet `feemilcayxlszizvedii` et rechargé PostgREST. L'API reconnaît désormais la colonne (HTTP 200, lecture `limit=0`). Aucun favori existant ni aucune politique RLS n'a été modifié. La migration complète, le secret, le cron et les fonctions Edge ci-dessous restent à déployer : l'ancien worker ne respecte pas encore les nouvelles options par trajet. Ce correctif est compatible avec la migration complète et ne vaut pas son application.

## Contrat conservé

`favorite_trips.alert_preferences` est nullable. Aucun favori existant n'est supprimé, recréé ou réabonné. `NULL` conserve tous les jours, l'approche historique soumise à l'opt-in global et à CONNECT+, et les retards/suppressions ; la nouvelle alerte de disponibilité reste désactivée pour ces anciens favoris.

Objet explicite : `weekdays` (ISO lundi=1…dimanche=7 ; `[]` suspend), `approaching`, `live_started`, `delay`, `cancellation`, `lead_minutes` (1…30), `stops_before` (1…5). Les préférences globales restent prioritaires. Les abonnements aux lignes restent indépendants : désactiver un trajet ne supprime pas les alertes déjà demandées pour une ligne entière.

Les jours choisis sont croisés avec `calendar`/`calendar_dates`, les suppressions administrateur et la date de service Europe/Paris. Les heures GTFS après 24:00 utilisent le jour de service précédent. Les arrêts répétés sont identifiés par l'heure enregistrée ; un cas ambigu ne déclenche pas d'alerte.

## Mise en production, dans cet ordre

1. Vérifier la présence de `20260911_trip_notification_events.sql`, des tables GTFS, des colonnes Cityway existantes et des tables optionnelles de suivi (`admin_trip_live_gps`, `cityway_vj_trip_map`, `cityway_stop_map`). Les erreurs d'une source optionnelle sont isolées et journalisées.
2. Appliquer `migrations/20260925120000_favorite_trip_alerts.sql`. Elle ajoute les préférences, fonctions et reçus de livraison, sans modifier les favoris. Elle crée un secret uniquement dans `favorite_trip_alert_worker_config`, table privée avec RLS et aucun droit `anon`/`authenticated`.
3. Depuis une session administrateur, transférer la valeur privée `invocation_secret` vers le secret Edge `TRIP_ALERT_CRON_SECRET`. Utiliser le gestionnaire de secrets ; ne pas copier cette valeur dans Git, un journal partagé ou la table de configuration des anciennes clés publiques. Les autres secrets APNS/FCM/Supabase restent ceux du déploiement actuel.
4. Appliquer `migrations/20260925120100_favorite_trip_alert_cron.sql`. Elle remplace le job minute existant en conservant URL et JWT, et ajoute `x-trip-alert-secret`. L'ancien worker ignore ce nouvel en-tête pendant cette courte transition.
5. Déployer les fonctions `notify-bus-approaching`, `notify-trip-delay`, `notify-trip-cancellation` avec leurs dépendances `_shared` mises à jour, dont `pushDelivery.ts`. Le nouveau worker refuse une invocation sans secret valide **avant toute lecture DB ou requête opérateur**. Le diagnostic public `GET ?test_push=1` est supprimé.
6. Vérifier le résultat d'une invocation cron authentifiée : `checked`, `networks`, `provider_fetches`, `claimed`, `sent`, `source_errors`. Tester un compte volontaire, les jours sélectionnés, le démarrage GPS administrateur et un rejeu minute. Aucun test local de ce dossier n'envoie de vraie notification.

Pour revenir au worker précédent, conserver les colonnes et tables additives ; elles n'altèrent pas les anciens favoris. Ne pas rétablir de schéma destructif. Le cron enrichi reste compatible avec l'ancien worker.

## Fiabilité et coût

- Une sélection paginée côté serveur filtre comptes, abonnement, jours, calendrier et fenêtre de départ (−90/+60 minutes) **avant** les flux temps réel. Après l'alerte d'approche livrée, ce trajet ne sollicite plus les sources ce jour.
- Les utilisateurs d'un même réseau partagent les requêtes GTFS/SIRI. Les URL identiques sont dédupliquées entre réseaux. Les configurations sont cachées 5 minutes et les motifs d'arrêts exacts 30 minutes dans l'instance chaude. Les positions ne sont jamais recopiées dans Supabase.
- Cityway Server R ouvre une souscription brève par réseau/hôte pour l'ensemble des lignes utiles. Une grille REST temps réel est partagée par ligne/date/sens. Le numéro de ligne vient d'une correspondance exacte ou du catalogue officiel limité au réseau/opérateur, avec cache partagé de 5 minutes. La paire de passages publiée valide le VJourney daté/enregistré ou un remplacement unique ; un mapping daté périmé ne suffit pas. Le canal SignalR fait autorité sur un LineId erroné dans le payload.
- Les activations GPS lisent `admin_trip_live_gps` par réseau/date/lignes, avec alias Cityway, état actif et fix de moins de 25 secondes. Cette source prend priorité pour la position et la progression d'une même course ; les prévisions opérateur explicites et fraîches restent utilisables, avec leur propre horodatage. Sans progression ou ETA publiée, elle déclenche uniquement « Le suivi de votre bus est disponible ».
- GTFS/SIRI/Cityway exigent une observation horodatée de moins de 180 secondes. Les horodatages manquants, futurs, données annulées et correspondances ambiguës sont écartés. Aucune proximité GPS ne devient arbitrairement « N arrêts » et aucune distance ne devient une ETA.
- L'approche se déclenche au premier seuil fiable atteint : minutes **ou** arrêts. Les minutes viennent d'une estimation opérateur au bon arrêt (ou de son retard explicite appliqué à l'horaire exact). Les arrêts viennent du rang publié dans le motif exact, avec un arrêt supplémentaire en transit vers le prochain arrêt.
- Les écritures n'ont lieu qu'à un événement : réservation et boîte de réception atomiques, badge une fois, tokens par lots, accusé groupé. Un reçu distinct identifie compte/réseau/course/arrêt/date/type. Les réservations durent 180 secondes, par lots de 24, avec budget de traitement de 110 secondes ; les appels push de suivi sont bornés. Une erreur totale reste réessayable tant que la condition est fraîche. Les reçus de plus de 8 jours sont purgés lors des réservations.
- L'expiration push est fixée à la construction de l'événement (120 secondes), puis transmise à APNS/FCM. Une file d'attente lente ne prolonge pas l'ETA. L'inbox reste consultable ; un succès fournisseur suivi d'une perte de réponse ne permet pas une garantie « exactement une fois » sur les appareils, mais l'identité de notification reste stable pour leur regroupement.

## Limites explicites

Un favori dont l'ancien trip_id n'existe plus dans le calendrier GTFS, ou une course Cityway dont la ligne et les passages ne peuvent pas être validés avec certitude, est conservé mais ne génère pas de notification de suivi automatique. Les favoris ne contenant que des identifiants Cityway bruts sans course/arrêt GTFS restent exclus par la sélection SQL. Il n'est jamais remplacé par un bus arbitraire de la ligne. Cityway sans offset utilise Europe/Paris, les dates .NET sont prises en charge ; les faux suffixes `Z` ne sont pas corrigés en inventant une heure fraîche. Une ETA absente n'est pas fabriquée.

Le suivi n'est interrogé que dans la fenêtre −90/+60 minutes autour de l'embarquement ; un très long trajet commencé bien avant ou un retard supérieur à une heure nécessiteraient une politique de fenêtre différente. Le cron donne une précision de déclenchement d'environ une minute, sous réserve des opérateurs et fournisseurs push. Il peut manquer le seuil d'un arrêt si cette étape est entièrement franchie entre deux exécutions ; le suivi instantané affiché dans l'application ne garantit pas une notification au même instant. Les quotas réels dépendront du nombre de courses actives distinctes et des sources disponibles, pas d'un abonnement Realtime par favori.

## Vérification locale

`node --test tests/*.test.mjs` exécute les régressions des parseurs, politique, worker, livraisons APNS/FCM et webhooks existants. Le worker est testé avec plusieurs comptes partageant une requête réseau et un rejet public sans IO.

`PGLITE_MODULE=/chemin/vers/@electric-sql/pglite/dist/index.js node --test --test-force-exit tests/favorite-trip-alerts.pgtest.mjs` exécute la migration dans PostgreSQL embarqué : préservation des anciens favoris, jours et exceptions, passage de minuit/DST, boucles, droits RLS, cron secret, dédoublonnage, réservation concurrente et rollback du badge. La dépendance de test utilisée est PGlite 0.5.8, sans base distante.
