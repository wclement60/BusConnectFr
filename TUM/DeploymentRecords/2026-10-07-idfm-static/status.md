# IDFM — état publié le 7 octobre 2026

## Publication

IDFM est activé sur https://gtfs.busconnect.fr dans la release `20261007-idfm-static-v3`, avec le profil opérateur `GTFS_IDFM_IMPORT_PROFILE=large-v1` vérifié dans le processus actif.

- Source officielle : https://eu.ftp.opendatasoft.com/stif/GTFS/IDFM-gtfs.zip
- Un réseau logique `IDFM`, toutes les agences (`agencyIds: []`).
- Version : `c0d98d36fae57165933c5fd7b82ffa9ddb76eccca5dc00d4995773f64b192dd0`.
- 63 agences, 2 026 lignes, 53 445 arrêts, 557 448 courses, 12 382 509 passages, 3 476 662 points de tracés.
- SQLite : 2 959 417 344 octets (2,756 Gio).
- Import isolé complet réussi en 531,6 secondes, sans événement OOM.
- Mise à jour activée toutes les 1 440 minutes ; prochaine échéance constatée : `2026-10-08T16:52:28.071Z` (18:52 à Paris).
- Archive serveur SHA256 : `091e6d4a45412c48e8cb6f50d5f9ff09de8aea3fc8166a1a222b6ce770c72786`.
- Sauvegarde des métadonnées avant publication : `/var/lib/busconnect-gtfs/backups/before-idfm-XPUevd/metadata.sqlite`. Ne pas la restaurer aveuglément sur des modifications ultérieures d’autres réseaux.

Le helper a vérifié la source, le hash, la politique d’import, le manifeste embarqué et les preuves de concordance API, puis publié via le manager avec leases et contrôle CAS du registre. STAR, tbm, lemet et bibus restent présents. Le catalogue ordinaire masque IDFM pour préserver les anciens clients ; les nouveaux clients demandent `/v1/networks?idfm_static=1`.

## iOS

Les lignes, arrêts, horaires, tracés, positions estimées et itinéraires utilisent le GTFS publié lorsque le registre active IDFM. L’API IDFM sert aux prévisions temps réel. Les catégories bus, métro, tram, RER et train sont conservées. Le projet iOS et le widget compilent ; le build validé a été installé et lancé dans le simulateur, puis relancé après activation IDFM (PID 45879). Aucune publication App Store ni modification d’Android publiée n’a été faite. La vérification visuelle est restée indisponible parce que le Mac était verrouillé.

Les favoris avec identifiants GTFS bruts ou enveloppes réversibles `idfm-gtfs|jour|IDFM:...` et `idfm-stop|STIF:...|séquence` sont résolus sans réécriture destructive. Les identifiants numériques Cityway n’ont pas de correspondance sûre : ils sont conservés et demandent une nouvelle sélection si nécessaire. Les destinataires push enregistrés sous d’anciens trip IDs enveloppés nécessitent une migration séparée ; ne pas annoncer une compatibilité complète des notifications IDFM.

Le pont temps réel utilise les identités exactes de course, ligne, jour, arrêt et séquence. Les prévisions uniquement disponibles via l’ancien secours PRIM/Transit ne sont pas encore raccordées : certaines courses restent donc théoriques. Aucune équivalence exhaustive de couverture temps réel n’est annoncée.

## Validation

- 286 tests serveur réussis ; 300 comparaisons indépendantes de l’algorithme d’itinéraires, 2 062 itinéraires comparés sans différence.
- 315 courses temps réel retrouvées sur leurs lignes GTFS exactes ; contrôle des arrêts, séquences, calendriers, événements et tracés sur cinq modes.
- 14/14 recherches réelles réussies, y compris neuf recherches avec paramètres iOS `max_transfers=2&limit=20` : 32–296 ms en direct et 656–2 028 ms avec correspondances.
- Après publication HTTPS : catalogues ancien/nouveau, toutes les lignes, agences, course, départs, trois itinéraires, STAR et TBM vérifiés. Six variantes publiques supplémentaires sans réponse déjà en cache ont réussi en 769–1 495 ms.
- Un premier itinéraire RER public a renvoyé 422, puis réussi après échauffement. Le premier échec n’a pas été chronométré ni son corps conservé ; les contrôles de code/paramètres et les répétitions indiquent une limite de temps à froid. Aucune garantie de latence à froid n’est établie. Le budget reste 3,5 s pour IDFM, 2 s ailleurs, worker de 256 Mio avec échéance 5 s.
- Tests iOS complémentaires : pont temps réel/favoris/timeline 76 par fuseau, positions 31, horaires 55, widget 32, ordre des départs 41, sources d’écran 51, transport IDFM 112. Les fuseaux Paris et Los Angeles ont été vérifiés quand applicables.

## Stockage et mises à jour

Le cache IDFM utilise des liens physiques vers les fichiers immuables. Le premier hash est contrôlé hors de la file SQL commune, avec réautorisation après préparation. Dans le même runtime, STAR froid a répondu en 2,286 s pendant ce hash. IDFM premier accès : 14,684 s ; lectures suivantes : 1–8 ms ; rematérialisation après éviction : 7 ms sans copie de 3 Gio. Les imports faits par le service alimentent directement la preuve de hash.

IDFM conserve la version courante, les deux dernières versions et toutes celles de moins de deux jours ; ce n’est pas un maximum de deux fichiers. Les autres réseaux gardent sept jours. L’admission conserve une réserve disque prudente et ne crédite que les copies réellement matérialisées, avec détection des changements concurrents. Un lien physique ne donne pas de crédit disque supplémentaire.

Le plafond de 3 Gio laisse environ 250 Mio de marge par rapport au fichier actuel. Un fichier plus gros sera refusé sans remplacer les horaires publiés ; ce petit VPS ne donne pas une capacité illimitée pour de futurs réseaux.

## Services sur réservation

Les deux premières tentatives ont révélé 14 courses GTFS-Flex valides sans événements fixes complets (Vexin et Sud Yvelines). La politique explicite `idfm-flex-windows-v1` les conserve dans les tables d’audit et exclut leurs 1 444 visites des horaires fixes, sans inventer d’heure ni retirer leurs lignes/arrêts. Les autres données incomplètes restent refusées.

## Preuves

Voir `isolated-import-success.json`, `api-validation-report.json`, `itinerary-probe-final.json`, `public-verification.json`, `public-itinerary-variants.json`, `runtime-preverify-probe.json`, `runtime-hardlink-probe.json`, `realtime-static-id-compatibility.json` et les audits GTFS-Flex du même dossier. Les anciens rapports d’échecs sont conservés comme diagnostic historique, pas comme état final.

Après contrôle de la publication et du planning, seules les copies SQLite et dossiers temporaires de la validation v3 ont été supprimés ; les rapports sont conservés. Espace disponible mesuré : 18 930 708 480 octets (environ 17,6 Gio). Le contrôle HTTPS final `/health` répond `ok`.

Après relance, la préférence iOS `gtfs.managedNetworks.v1.https://gtfs.busconnect.fr` contient bien `IDFM` : le simulateur a reçu l’activation depuis le catalogue publié. Seule cette préférence de sélection des réseaux a été inspectée, sans modifier comptes ni favoris.
