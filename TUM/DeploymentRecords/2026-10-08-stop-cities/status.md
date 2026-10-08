# Communes sous les arrêts — 8 octobre 2026

## Résultat

Correction publiée sur `https://gtfs.busconnect.fr` et compilée/installée dans le simulateur iOS existant. Aucune publication App Store effectuée.

Le chemin GTFS publié ne recevait plus l’enrichissement des villes de l’ancien système. Le VPS fournit maintenant `stop_city`, que les modèles iOS conservent jusqu’aux timelines, cartes, horaires d’arrêt et métadonnées de favoris. Les identifiants, noms bruts, horaires et coordonnées GTFS sont conservés. STAR conserve la commune documentée dans `stop_desc` ; les descriptions libres des autres réseaux ne deviennent pas des villes.

Les communes sont déterminées localement à partir des coordonnées et des contours administratifs français 2026 (source IGN / contributeurs OpenStreetMap via data.gouv.fr, ODbL 1.0). Les arrondissements municipaux sont remplacés par leur commune parente. Les coordonnées manquantes peuvent utiliser celles de la station parente ; les positions ambiguës ou hors couverture restent sans commune. La ville de l’arrêt précédent n’est pas propagée dans ces cas.

Référence SQLite avec index spatial, cache borné et aucune requête de géocodage externe par utilisateur. La même logique s’applique aux réseaux présents et aux nouveaux GTFS du VPS, sans réimport pour ajouter les villes. Le référentiel géographique est le millésime 2026 ; il n’est pas prétendu actualisé chaque jour. Le calendrier de mise à jour des GTFS reste indépendant et inchangé.

Attribution, provenance et base géographique redistribuable : `https://gtfs.busconnect.fr/geography/`, également liée dans les mentions légales iOS.

## Publication

- Release active : `/opt/busconnect-gtfs/releases/20261008-stop-cities-v1`.
- Release précédente conservée : `/opt/busconnect-gtfs/releases/20261008-idfm-line-labels-v1`.
- Archive SHA-256 : `6b90057a985bc561d1f30cb73dca85980f946c8688e7da9c1486fa82b0c59097`.
- SQLite géographique SHA-256 : `927207e4757ed801902fcede9d2e7f1a1102029b87547bc5ad67a6bf67f037b2`.
- Namespace des réponses : `busconnect-gtfs-response-v4`.
- Activation après vérification de l’absence d’import actif ; santé OK et profil IDFM `large-v1` conservé.
- Aucun snapshot GTFS réimporté/modifié, aucun compte/favori édité.
- Contrôle public du 7 octobre à 23:35 UTC (8 octobre, 01:35 à Paris) réussi. Mise à jour quotidienne IDFM toujours activée, prochaine échéance observée `2026-10-08T16:52:28.071Z`.

## Vérifications

- Suite serveur complète : 307 tests réussis, aucun échec (`server-tests.log`).
- Tests du constructeur géographique : 16 contrôles ; tests iOS de ville : 32 contrôles dans chacun des fuseaux Paris et Los Angeles, plus régressions client/adaptateur/géographie/favoris.
- Compilation complète Debug iPhone Simulator, application et widget : `BUILD SUCCEEDED` (`/private/tmp/busconnect-stop-cities-build.log`).
- Probe VPS isolé avant activation, mêmes snapshots que la production, workers limités à 5 secondes et 256 MiB : 10 cas utiles réussis à froid et à chaud, données brutes strictement identiques hors champ `stop_city`. Communes présentes pour 2 000/2 000 arrêts de catalogue, 112/112 visites sur cinq modes IDFM et 219/219 arrêts de lignes. Catalogue IDFM : 305 ms froid / 45 ms chaud ; mémoire maximale des cas réussis : environ 95,9 MiB. Voir `vps-query-probe.json`.
- Après activation, API publique : catalogue IDFM de 1 000 arrêts, trajets bus/métro/RER/train/tram (112 visites), STAR Rosa Parks (3 arrêts), TBM Avenue Gambetta (5 arrêts). Champs GTFS antérieurs strictement inchangés et villes renseignées sur tous ces échantillons. Licence/provenance/téléchargement HEAD vérifiés. Voir `public-verification.json`.
- La première lecture IDFM après redémarrage a pris 13,1 s (validation initiale du snapshot existante) ; ne pas confondre ce coût avec les mesures de requêtes déjà initialisées.
- Vérification visuelle CUA dans iPhone 17 Pro Max iOS 26.4 après installation du nouveau binaire : timeline N01 affichant `Paris` sous Barbès - Rochechouart, Magenta - Maubeuge - Gare du Nord, La Fayette - Magenta - Gare du Nord et Gare de l’Est ; commune également visible dans les repères de la carte.

## Limite préexistante constatée

L’endpoint de carte globale `/map-data` TBM et IDFM dépasse la limite de 5 secondes sur la release précédente comme sur cette release. Le probe le distingue des régressions. iOS utilise les endpoints paginés routes/stops/route-shape-index et ne dépend pas de cet endpoint. La carte du site utilise `/map-data` : cette limite reste à traiter séparément ; cette correction ne la résout pas. Le VPS n’a pas de cache de réponses partagé/persistant qui aurait été perdu avec le namespace v4.
