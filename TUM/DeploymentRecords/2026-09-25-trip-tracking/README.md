# Mes trajets : jours, suivi et alertes

Refonte de l'application iOS et du traitement des notifications. La première livraison était entièrement locale. Après le signalement de l'erreur d'enregistrement, le correctif serveur minimal ci-dessous a été appliqué le 25 septembre 2026. Les nouveaux traitements de notification ne sont pas encore déployés ; aucun push de test n'a été envoyé.

## Correctif de l'enregistrement appliqué au serveur

Projet vérifié : `feemilcayxlszizvedii`, identique à la configuration iOS. La colonne `favorite_trips.alert_preferences` était absente. Le fichier `favorite-trip-preferences-hotfix.sql` a été exécuté : ajout nullable JSONB et rechargement du schéma PostgREST, sans modification des lignes existantes ni des politiques RLS.

Vérifications après application : droits INSERT/UPDATE du rôle `authenticated` conservés ; lecture API `select=alert_preferences&limit=0` réussie (HTTP 200, aucune donnée utilisateur demandée). Il n'est pas nécessaire de recompiler l'application pour retenter l'enregistrement.

Ce correctif débloque la sauvegarde des jours et options. Il n'active ni le nouveau worker, ni le cron, ni les nouvelles alertes. L'ancien traitement serveur ne tient pas encore compte de ces options : la migration complète et les déploiements décrits dans le guide restent nécessaires. Le correctif est compatible avec la future migration complète (`ADD COLUMN IF NOT EXISTS`) ; celle-ci n'a pas été marquée comme appliquée.

## Parcours utilisateur

- L'ajout depuis les horaires ou la carte propose départ, arrivée, puis jours et alertes.
- Les jours utilisent le calendrier de circulation du trajet. « Pause » conserve le favori sans suivi ni alerte. Le menu « Tous mes trajets » permet de retrouver les favoris masqués par la date ou mis en pause.
- Un favori existant conserve ses données. Modifier ses arrêts utilise une mise à jour atomique ; un échec ne supprime plus le favori.
- Chaque carte affiche le suivi disponible, sa source et l'âge de la mesure. L'estimation d'arrivée et le nombre d'arrêts proviennent de données réelles correspondant à la course. Le GPS conducteur seul indique une position disponible, sans inventer une heure d'arrivée.
- « Voir le trajet » ouvre la course et la date choisies. Une course introuvable est signalée, sans ouvrir silencieusement un autre bus.
- Les réglages globaux de notification, l'autorisation iOS et l'accès CONNECT+ existant restent applicables. Enregistrer des jours ne change pas ces autorisations.

## Coût des vérifications

L'écran arrête son suivi quand il disparaît, que l'onglet change ou que l'application passe en arrière-plan. Il ne vérifie le temps réel que dans une fenêtre autour du trajet. Les flux sont regroupés par réseau et les connexions Cityway partagées par ligne. Les réglages, calendriers et informations manuelles ont des caches distincts. Aucun historique de positions supplémentaire n'est enregistré par ce suivi.

Le serveur filtre les favoris et leurs jours avant de consulter les opérateurs, partage les consultations entre destinataires et réserve les événements de notification de façon atomique. Les nouvelles écritures correspondent aux événements à notifier, pas à chaque position GPS. L'expiration APNs/FCM limite à deux minutes la mise en attente des nouvelles alertes de suivi. Le rattrapage local ignore les alertes de suivi de plus de cinq minutes.

Ces protections limitent les requêtes et doublons ; elles ne constituent pas une mesure de consommation en production.

## Déploiement

Consulter le [guide de déploiement du backend](../../../supabase/TRIP_TRACKING_ROLLOUT.md) à la racine du dépôt parent. Il décrit la migration additive, le secret du traitement planifié et les fonctions à publier avant de distribuer l'application.

Sans la nouvelle colonne de réglages, les anciens favoris restent lisibles. Une tentative d'enregistrement de nouveaux réglages affiche une erreur explicite pour éviter de perdre silencieusement les jours et alertes choisis.

Les notifications temps réel nécessitent une course et un arrêt identifiables avec certitude dans les données du réseau. Une correspondance Cityway manquante ou un flux périmé ne produit pas d'estimation inventée.

## Vérification locale

- Compilation Xcode de l'application et de ses extensions pour le simulateur iOS, sans signature.
- Tests Swift : préférences et compatibilité des favoris ; ouverture de la course exacte ; heures de service après minuit et changements d'heure ; fraîcheur, index d'arrêts et suivi ; rattrapage push ; identité et statut des courses administrateur.
- Tests backend : politique d'alerte et adaptateurs, expiration APNs/FCM, comportement du traitement planifié et migration dans PostgreSQL embarqué. Aucun appel à APNs, FCM ou à une base de production n'est nécessaire pour ces tests.

Résultat final : compilation `BUILD SUCCEEDED` pour le simulateur iOS ; 123 tests Node et 6 tests PostgreSQL réussis sur le backend intégré. Les suites Swift passent : suivi (42 assertions), préférences (28), ouverture exacte (7), heures de service (10), erreurs Supabase (40), statut administrateur (46), identité administrateur (36), et rattrapage des notifications.

Les 17 fichiers backend intégrés sont recensés avec leurs empreintes dans `backend-delivery-manifest.json`. Les versions locales précédentes des fichiers remplacés sont conservées dans `backend-before/`. Le comportement avec les flux opérateurs et les notifications de production reste à vérifier après déploiement sur un compte de test volontaire.
