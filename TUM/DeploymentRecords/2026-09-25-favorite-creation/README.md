# Ajout de trajet : parcours dédié

Depuis Mes trajets, Ajouter ouvre désormais `AddFavoriteTripView`. Ce parcours dispose de ses propres pages : réseau → ligne → date et direction → départ → arrêts → jours et alertes. Il ne réutilise plus `NetworksView`, `LinesView` ou les écrans de carte pour choisir un favori.

Les réseaux présentent leur logo, leur région et une catégorie Urbain / Interurbain lorsqu’elle est renseignée. Les valeurs techniques des fournisseurs ne sont pas affichées comme catégories ; une donnée inconnue reste « Réseau de transport ». Les recherches et filtres sont locaux.

Le catalogue et les horaires sont chargés à la demande et mis en cache pendant cinq minutes ; les appels simultanés identiques sont regroupés. Les réseaux Storage conservent leur chemin de lecture dédié. L’ajout ne démarre aucun suivi GPS ni aucune boucle temps réel. La sauvegarde relit seulement la course concernée, et son éventuel ancien identifiant Cityway, pour reconnaître les favoris existants et une réponse d’enregistrement perdue.

Les horaires Cityway proviennent du mode théorique. Les correspondances datées vers GTFS ne sont utilisées que si elles identifient exactement la course et tous ses arrêts ; sinon les identifiants opérateur restent ensemble. Aucun rapprochement par horaire voisin n’est effectué.

## Validation

- Compilation de l’application et des extensions : `xcodebuild`, Debug, simulateur iOS, sans signature — réussie.
- `Tests/run_favorite_trip_creation_tests.py` : 25 vérifications hors réseau.
- `Tests/run_favorite_trip_catalog_tests.py` : cache, regroupement de requêtes, catégories, visibilité et tri des lignes, isolation Storage, identifiants exacts et reprise après erreur — réussis.
- `Tests/run_favorite_trip_creation_persistence_tests.py` : 39 vérifications de réconciliation et d’identités historiques.
- Régressions des préférences : 28 vérifications ; état du calendrier : 19 vérifications — réussies. Les erreurs HTTP affichées par la suite des préférences sont des réponses simulées volontairement.

## Aperçus

Les captures utilisent les fichiers SwiftUI réels dans une application isolée avec données fictives et services en mémoire. Les logos sont issus du bundle de compilation local existant. Les noms et horaires de démonstration ne sont pas des données de transport vérifiées. Les pages Ligne et Départ sont ouvertes directement par le support d’aperçu ; leur capture ne représente pas la pile de navigation complète de l’application.

[Réseaux](previews/networks-standard.png) · [Lignes](previews/lines-standard.png) · [Départs](previews/departures-standard.png). Les variantes sombres et en grande taille de texte sont également conservées. Inspection visuelle effectuée ; aucun enregistrement réel de favori ni test de bout en bout sur un compte utilisateur.

Ce changement n’a déployé aucun service de notifications. Leur état reste décrit dans [le dossier de suivi](../2026-09-25-trip-tracking/README.md).

## Correctif de visibilité du dernier arrêt

Le formulaire excluait visuellement le dernier arrêt à l’étape Départ via `dropLast()`. Il affiche désormais tous les arrêts dans l’ordre `stop_sequence` ; ceux sans passage suivant portent « Arrivée uniquement · fin de cette course » et ne permettent pas de commencer un segment impossible. L’étape Arrivée garde tous les passages après le départ, dernier arrêt compris. Les occurrences d’une boucle restent distinctes et un horaire d’arrivée seul reste valide.

Validation : build iOS réussi ; 24 vérifications du sélecteur (`run_favorite_trip_stop_selection_tests.py`) et 29 du service de création. Aucun appel serveur ajouté. Le réseau, la ligne et la course du signalement n’ont pas encore été précisés : ces contrôles ne prouvent pas que la source opérateur fournit tous les arrêts d’un cas réel donné.

Aperçus du correctif inspectés : [départ](previews/terminus-departure.png) et [arrivée](previews/terminus-arrival.png). Le support isolé utilise des données fictives et initialise l’étape Arrivée avec un départ et un terminus sélectionnés ; ce n’est pas un test automatisé des interactions.
