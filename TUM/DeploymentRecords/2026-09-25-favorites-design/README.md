# Favoris : interface simplifiée

La refonte concerne « Mes trajets », l'ajout et la modification d'un favori, ainsi que les boutons présents sur la carte et les horaires.

- Deux vues explicites : « Par jour » et « Tous mes favoris ». Les favoris en pause restent faciles à retrouver.
- Bouton Ajouter et parcours réseau → ligne → horaire → arrêts → jours et alertes. Le parcours se ferme après la sauvegarde réelle d'un trajet.
- Cartes neutres, badge de ligne coloré, arrêts complets, horaires alignés et état du bus en langage courant. La source technique du suivi est masquée ; seule la fraîcheur de la mise à jour est affichée.
- Ajout guidé, modification directe des réglages existants, raccourcis En semaine / Tous les jours / Pause, interrupteur des alertes et options détaillées repliables.
- Retrait confirmé, état d'enregistrement visible, protection des modifications non sauvegardées et aucune écriture si les réglages n'ont pas changé.
- Suivi limité aux trajets proches du départ dans les deux modes et suspendu pendant les formulaires (correctif du suivi du 25 septembre). Invalidation du calendrier après modification des jours ; suppression des données temps réel d'une ancienne date avant de charger la suivante.

## Validation

Compilation complète de l'application et des extensions pour simulateur iOS, sans signature. Suites Swift : suivi (42 assertions), préférences (28), course exacte (7), horaires nocturnes (10), concurrence et cache calendrier (19), soit 106 vérifications réussies.

Les captures proviennent d'une petite application d'aperçu isolée utilisant les composants SwiftUI réels avec des données fictives, sans requête serveur. Les cartes et formulaires ont été inspectés en taille de texte standard et agrandie. L'en-tête de la capture des cartes est un support d'aperçu, pas la navigation complète de l'application. Les interactions automatisées avec Simulator n'ont pas pu être contrôlées par l'outil d'interface (expiration de délai) ; elles ne sont donc pas présentées comme testées de bout en bout.

Aperçus : [cartes](previews/cards-light.png), [réglages](previews/edit-light.png), [ajout](previews/add-departure-light.png). Les variantes sombres et en grande taille de texte sont conservées dans `previews/`.

L'état du déploiement des notifications reste décrit dans [le dossier de suivi](../2026-09-25-trip-tracking/README.md).
