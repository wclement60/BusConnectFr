# IDFM — libellés des lignes, 8 octobre 2026

## Correctif publié

Le GTFS IDFM contient 1 883 lignes dont le nom long manque ou répète le numéro. Le VPS ajoute `route_display_name` sur `routes`, `route`, `stop-routes` et `stop-routes-batch`, sans modifier le GTFS brut ni réimporter le réseau.

Les destinations textuelles des courses sont dédoublonnées. Pour les trains/RER, ou un headsign vide, numérique ou identique au numéro de ligne, le nom du dernier arrêt remplace les codes mission. Toutes les variantes du snapshot sont conservées ; deux noms sont reliés par `↔`, davantage par `/`. Un nom long déjà utile reste prioritaire. Les autres réseaux restent inchangés.

L’adaptateur iOS décode le champ optionnel et le transmet à tous les `BusRoute`, avec repli sur le nom long brut. La recherche, les favoris et les cartes utilisent ce même modèle. Aucun appel supplémentaire depuis iOS et aucun retour à une API de catalogue statique.

- Release active : `/opt/busconnect-gtfs/releases/20261008-idfm-line-labels-v1`.
- Release précédente : `/opt/busconnect-gtfs/releases/20261007-idfm-static-v3`.
- Archive SHA256 : `6cde5db5c341f325b899f10596a41c219cab18c03a914bc0b807007385a79ca8`.
- Cache des réponses : namespace `busconnect-gtfs-response-v3`.
- Snapshot conservé : `c0d98d36fae57165933c5fd7b82ffa9ddb76eccca5dc00d4995773f64b192dd0`.
- Import quotidien et profil `large-v1` conservés ; prochaine échéance constatée : `2026-10-08T16:52:28.071Z`.

## Vérification

- 291/291 tests serveur passent. La première tentative sous sandbox a échoué sur l’ouverture de ports HTTP locaux ; l’exécution autorisée complète passe.
- Tests Swift de décodage, adaptateur (Paris/Los Angeles), cache, recherche, favoris et catalogue/navigation passent (60 contrôles pour ce dernier).
- Build iOS et widget réussi, installé et lancé dans le simulateur `BBAFF7A1-6DF0-49CC-BDAC-82D7D0EADF84`, PID 64280. Aucune publication App Store.
- Vérification visuelle dans le simulateur : métro 1 « Château de Vincennes ↔ La Défense », métro 3 « Gallieni ↔ Pont de Levallois - Bécon », métro 4 « Bagneux - Lucie Aubrac ↔ Porte de Clignancourt » ; les variantes restent affichées par le défilement existant.
- Contrôle HTTPS : les 2 026 lignes, tous leurs champs bruts et la version sont strictement identiques avant/après, hors le nouveau champ. 1 883 libellés enrichis, cohérence catalogue/détail, RER sans codes mission, STAR et TBM accessibles, ancien catalogue IDFM masqué conservé.
- Calcul du helper final sur le VPS : pages de 1 000 lignes en 1 473 / 1 884 / 438 ms ; RER A seul 472 ms ; RSS maximal environ 79 Mio. Réponses sous la limite de cache de 1 Mio.
- Le premier accès HTTPS après redémarrage a pris 15,457 s, incluant la vérification existante du fichier de près de 3 Gio. Les pages suivantes ont pris 2,258 s et 0,542 s. Ne pas confondre coût du calcul des noms et initialisation du snapshot à froid.

Le serveur a été publié avant le lancement du nouveau binaire : ses caches de catalogue en mémoire démarrent donc avec les nouveaux champs. Un ancien processus déjà ouvert peut conserver ses noms jusqu’à relance ou nouvelle publication GTFS.

Preuves : `public-verification.json`, `query-performance.json`, `server-tests.log` et `ios-build.txt`.
