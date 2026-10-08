# Destinations IDFM — 8 octobre 2026

## Correction publiée

Les données réelles du RER B contiennent des codes mission dans `trip_headsign` (exemple `SCAL`, avec `SCAL46` dans `trip_short_name`). Le bus V2 (`IDFM:C01361`) fournit `Aller` et `Retour`. L’app affichait ces champs bruts dans les directions et certaines projections de timeline.

Le serveur conserve les champs et identifiants bruts et ajoute `trip_display_headsign` aux projections de courses, ainsi que `display_terminus_names` aux directions. Pour IDFM, les courses ferroviaires utilisent le nom de leur dernier arrêt exact. Les autres modes conservent leurs libellés utiles ; les libellés vides, numériques, identiques au numéro de ligne ou génériques Aller/Retour utilisent le dernier arrêt. Les types métro, y compris 109, conservent les destinations textuelles utiles. Aucun découpage arbitraire des codes mission et aucune sélection de terminus par popularité.

Les branches et services courts restent disponibles. Les directions sont dédupliquées par destination à l’affichage. Le titre de ligne enrichi reste exhaustif, mais DirectionView limite sa hauteur à trois lignes (texte complet conservé pour l’accessibilité).

iOS décode séparément brut et présentation ; les directions, timelines, horaires d’arrêt, cartes et métadonnées de favoris utilisent la destination. Un champ affiché explicitement vide empêche de réafficher une mission inconnue. Un champ absent conserve la compatibilité avec l’ancien contrat. Les favoris historiques peuvent comparer le libellé brut ou affiché, en conservant les contraintes exactes de route, date, arrêt, heure et l’obligation d’un seul trip_id. Les identités utilisées par le temps réel ne changent pas. Aucun appel réseau iOS supplémentaire.

## Déploiement

- Release active : `/opt/busconnect-gtfs/releases/20261008-idfm-destinations-v1`.
- Release précédente conservée : `/opt/busconnect-gtfs/releases/20261008-stop-cities-v1`.
- Archive finale SHA-256 : `1a5f19d033f5329981d62dd27cc37e5ce5ec37e82a6199d369580a7caf3359f4`.
- Cache des réponses : namespace `busconnect-gtfs-response-v5`.
- Même snapshot IDFM : `c0d98d36fae57165933c5fd7b82ffa9ddb76eccca5dc00d4995773f64b192dd0` ; aucun réimport.
- Référence des communes 2026 réutilisée depuis la release précédente via le répertoire `data`, contenu inchangé et endpoint de provenance vérifié après publication.
- Activation après contrôle des verrous d’import ; santé OK et profil d’import IDFM `large-v1` conservé.
- Mise à jour quotidienne toujours active ; prochaine échéance observée : `2026-10-08T16:52:28.071Z`.
- Compilation iOS installée dans le simulateur iPhone 17 Pro Max iOS 26.4. Aucune publication App Store effectuée.

## Vérifications

- Serveur : **315/315 tests réussis**, dont les destinations, labels génériques, compatibilité hors IDFM, pagination, projections, identité des itinéraires et index du dernier arrêt.
- iOS : client, adaptateur/cache/Config, création de favoris (102 contrôles), horaires d’arrêt (56 dans chacun de deux fuseaux), écrans/cartes (53 × 2), temps réel/hydratation des favoris IDFM (77 × 2).
- Compilation complète application et widget : `BUILD SUCCEEDED` dans `/private/tmp/busconnect-idfm-destinations-build.log`.
- Probe isolé du vrai VPS : **15 cas réussis**, workers limités à 5 s / 256 MiB. Comparaison stricte des champs existants avec la release précédente, hors seuls champs de présentation. RER B : directions à 208 ms à froid, 83 ms à chaud ; page de 547 courses à 151 / 52 ms. V2 : directions à 111 / 3 ms. Les probes ne modifient pas les snapshots.
- Le premier prototype ajoutait trop de normalisations répétées. La version finale mémoïse les tuples exacts par connexion (8 192 entrées / 2 MiB estimés maximum) : catalogue de 1 000 lignes à 2 242 ms à froid / 1 923 ms à chaud, contre 3 778 / 3 219 ms avant cette optimisation. La baseline du dernier essai prenait 1 754 ms. Ces mesures ne représentent pas les réponses déjà présentes dans le cache HTTP.
- API publique après activation : **11 contrôles réussis**, V2 et RER B, routes/directions/trips/trip, champs GTFS bruts inchangés, villes conservées, source géographique et calendrier automatique vérifiés (`public-verification.json`).
- Vérification visuelle dans le simulateur : la liste de lignes affiche `Bus V2, Avara - Gymnase Vallée aux Renards ↔ Pasteur`. Les deux cartes de direction affichent `Pasteur` et `Avara - Gymnase Vallée aux Renards`. RER B vérifié par API et tests de projection iOS ; la fenêtre active du simulateur a changé pendant la navigation suivante, sans capture visuelle finale du RER B.

Exemple exact vérifié : `IDFM:TN:SNCF:ac7bd91b-b43b-4e9d-92c5-4634fc2c75dd` conserve `SCAL` / `SCAL46` et affiche `Robinson`. V2 `IDFM:PARISSEINEMOBILITES:20709841` conserve `Aller` et affiche `Avara - Gymnase Vallée aux Renards`.

## Référence

Les bonnes pratiques GTFS distinguent le libellé de destination voyageur des noms de ligne et recommandent de suivre l’affichage du véhicule : https://github.com/google/transit/blob/master/gtfs/best-practices/best-practices.md. La correction s’appuie sur le contenu du GTFS IDFM effectivement publié, sans supposer le fonctionnement interne de Transit ou de l’application IDFM.
