# IDFM N12 — horaires de nuit et footer temps réel

Correction iOS du 8 octobre 2026. Aucun changement du flux GTFS, du VPS ou des règles Supabase.

## Causes constatées

- La course N12 `IDFM:stif:local-264587-C01420-72023` possède un départ GTFS à `25:37:00` le **7 octobre**, soit 01:37 le 8. La capture publique à 01:53 contenait 46 prévisions de cette course, déclarées au jour de service du 7. L’écran utilisait le 8 et la jointure exacte rejetait ces prévisions. Voir `public-evidence.json` et la fixture N12 dans `Tests/Fixtures`.
- Le contrôle dans le simulateur a ensuite révélé une erreur **401 / PGRST301** sur les lectures des perturbations publiques utilisant la session du compte. Le même accès public anonyme réussit pour les cinq tables concernées. Le helper refusait alors de publier les prévisions, et les positions estimées disparaissaient également. Seules les traces N12 sans informations privées sont conservées dans `simulator-before-public-read-fix.log`.
- L’ordre d’affichage fusionnait les séquences GTFS 0 et 1 dans une même cellule. La séquence source est désormais conservée séparément de l’ordre d’affichage.

## Corrections

- Chargement des services de la veille qui traversent la journée civile, avec le jour de service de chaque course. Les lectures de calendriers conservent leur contrat par jour de service.
- Identité d’affichage `jour + trip_id`, caches d’hydratation et statuts manuels isolés par jour. Identifiants GTFS bruts conservés pour les données, favoris et jointures.
- Les deux timelines transmettent le jour de service aux prévisions, favoris, outils manuels et conversions horaires.
- Footer « En ligne » seulement pour des prévisions fraîches correspondant à la course et au jour affichés. Aucun identifiant synthétique `approx_…` comme numéro de parc ; les véritables numéros de véhicules restent disponibles.
- Lecture anonyme explicite des perturbations publiques, limitée à cinq tables, avec filtre réseau, GET seul et validation des réponses. Aucun changement de session, de règles d’accès, de lecture des comptes ou d’écriture administrative. Les erreurs de lecture restent bloquantes pour la composition des prévisions.

## Validation

- Core : prévisions IDFM 83 contrôles × 2 fuseaux ; positions 32 × 2 ; hydratation des occurrences nocturnes et AppData/Config réussies. Voir `core-regression-notes.md`.
- Timelines : 34 contrôles × 2 fuseaux (fraîcheur, identité, jours, séquence 0, annulations et rechargement).
- Régressions : sources des écrans 53 × 2 ; hydratation 35 ; statuts manuels 46 ; identité admin 50 ; ouverture favoris 58 ; sérialisation des horaires favoris 10 ; horaires arrêt 56 × 2 ; identité véhicules 24 ; départs/terminus exceptionnels × 2 fuseaux.
- Concurrence du helper temps réel : **15 contrôles × 2 fuseaux réussis** ; chargement simultané, priorité des corrections manuelles et refus de prévisions en cas d’échec de lecture publique.
- Transport public : **36 contrôles réussis**, dont session invalide, absence de modification des jetons, lecture anonyme limitée aux tables publiques et propagation des erreurs.
- Compilation finale : **BUILD SUCCEEDED**, app installée et lancée sur le simulateur existant. Les copies temporaires d’installation ont été retirées après vérification du lancement.
- Vérification visuelle finale à 02:13, N12 vers Pont de Sèvres : **« En ligne »** dans le footer, horaire Cimetière **02:14 au lieu de 02:13 (+1 min)**, Juin - Rolland 02:15 (+1 min), Maréchal Juin 02:16 (+1 min). Noms des communes et distances visibles ; marqueur estimé affiché sans identifiant `approx_…` dans le footer. Aucune donnée réelle ou annulation de production modifiée pour ces tests.

## Livraison

Version iOS locale destinée au simulateur existant `BBAFF7A1-6DF0-49CC-BDAC-82D7D0EADF84` / `com.bustum.app`. Aucune publication App Store et aucun déploiement serveur réalisés pour cette correction.
