# Horaires des favoris et diagnostic des alertes — 25 septembre 2026

## Application iOS

La capture de 16:13 affichait 16:15 pour un départ prévu à 16:10, mais indiquait +6 minutes. L'heure conservait la minute de la prévision opérateur tandis que le badge arrondissait les secondes au plus proche. Le badge compare désormais les deux minutes affichées, avec leurs dates : 16:15 correspond à +5, et +6 apparaît à 16:16. La précision de la prévision et le calcul du compte à rebours restent conservés.

Une carte dont l'alerte d'approche est explicitement demandée indique maintenant si CONNECT+ est requis ou si l'option globale du compte est désactivée. Le bouton ouvre les réglages du favori. Ce message n'ajoute aucune requête réseau et n'active aucune préférence ni aucun abonnement. Il attend le chargement du compte et reste masqué pour les favoris en pause, les trajets passés et les courses annulées.

Fichiers : `Features/MainTabView.swift`, `Tests/FavoriteTripTimeDisplayRegressionTests.swift`, `Tests/run_favorite_trip_time_display_tests.py`.

## Vérifications effectuées

- 26 assertions de régression Swift passent : secondes, retard, avance, passage de minuit, heures GTFS au-delà de 24 heures et changements d'heure.
- Compilation Debug pour simulateur iOS réussie, arm64 et x86_64.
- Application installée et lancée dans le simulateur iPhone existant. Aucune réception de notification réelle n'a été validée.

## Diagnostic serveur, lecture seule

Le compte connecté au simulateur possède un appareil enregistré, mais `notify_bus_approaching` est désactivé et la date d'accès CONNECT+ n'est pas active. Les deux conditions bloquent l'approche selon les règles existantes. Elles n'ont pas été modifiées automatiquement.

Le cron historique est actif chaque minute et la fonction d'approche existante est déployée. En revanche, les RPC `favorite_trip_alert_candidates_v1` et `claim_favorite_trip_alerts_v1` ne sont pas installées : le nouveau traitement des options par favori n'a donc pas été activé. Un cron marqué réussi indique l'envoi de la requête HTTP, pas la réception d'un push sur l'appareil.

La correction Cityway et ses validations sont documentées séparément dans `../2026-09-25-cityway-alert-fix/`. L'activation serveur nécessite la livraison complète décrite dans `../../../supabase/TRIP_TRACKING_ROLLOUT.md` depuis la racine Git ; aucun déploiement n'est compris dans les vérifications ci-dessus.
