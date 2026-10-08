# Favoris : horaires temps réel et ouverture de course — 25 septembre 2026

## Correctifs

- Les favoris lisent les prévisions explicites Cityway (`realDateTime`) de la ligne, même sans coordonnées GPS. Les réponses sont partagées par réseau/ligne/jour, avec cache de 30 secondes et regroupement des requêtes simultanées. La surveillance reste limitée aux favoris proches de leur horaire pendant la consultation de l'écran. Aucune écriture Supabase supplémentaire.
- Chaque prévision conserve son propre horodatage, indépendant des positions du bus. Une position seule ne crée pas d'heure réelle ; une prévision périmée ne devient pas fraîche à la réception d'une position. Une lecture sans nouvelle prévision conserve brièvement la dernière prévision valide, sans modifier son horodatage.
- La carte favori affiche l'heure prévue/corrigée, le retard ou l'avance et l'icône Naolib déjà utilisée dans les horaires. Rouge en retard, orange en avance, vert à l'heure. Les informations de position périmées sont masquées même si une prévision reste valide. Les statuts manuels gardent la priorité. Les noms des fournisseurs ne sont pas affichés.
- L'ouverture d'un ancien favori résout l'identifiant Cityway avec le mapping du jour. Un ancien hash local n'est pas traité comme une identité Cityway. En secours, seule une course unique avec les deux arrêts et les deux heures théoriques exactes peut être sélectionnée. Les chargements interrompus ne sont plus annoncés comme une absence de service.

## Validation

Compilation complète du workspace iOS et régressions ciblées dans `Tests/`. Les tests utilisent les fonctions Swift réelles avec des données contrôlées ; ils ne prouvent pas la disponibilité d'un véhicule particulier chez l'opérateur.

Les cinq images de `previews/` montrent le composant réel `FavoriteTripCard` et l'icône `NaolibRealtimeIcon` dans une application SwiftUI isolée sur simulateur iPhone 17 Pro Max. Les trajets et les prévisions y sont des fixtures locales : ponctualité, retard, avance, GPS seul, prévision périmée. Aucun appel backend ni envoi de notification pour ces captures.

Aucun déploiement serveur ni modification des favoris enregistrés pendant cette correction. La version de l'app recompilée est nécessaire pour recevoir les changements.

Résultats des régressions exécutées :

- `run_favorite_trip_realtime_tests.py` : 25 contrôles.
- `run_favorite_trip_forecast_binding_tests.py` : 29 contrôles.
- `run_favorite_trip_prediction_tests.py` : 19 contrôles.
- `run_favorite_trip_focus_tests.py` : 31 contrôles.
- `run_favorite_trip_cityway_identity_tests.py` : 27 contrôles.
- `run_favorite_trip_tracking_tests.py` : 42 contrôles.
- `run_favorite_trip_calendar_state_tests.py` : 25 contrôles.
- `run_line_schedule_admin_identity_tests.py` : 41 contrôles.

Soit 239 assertions ciblées réussies. La relecture a aussi vérifié le passage de minuit, la priorité des retards manuels et la séparation entre âge du GPS et âge de la prévision. La grille chargée doit correspondre au jour sélectionné lors de l'ouverture du favori.
