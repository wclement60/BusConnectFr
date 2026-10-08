# IDFM : source Bus Tracker et courses natives — 28 septembre 2026

## Résultat

Le réseau IDFM utilise désormais comme source principale le même flux public que Bus Tracker, pour tous les modes. Les courses gardent leurs identifiants GTFS natifs au lieu de dépendre d'un rapprochement avec les identifiants horaires Cityway. L'interface reste celle de Bus Connect ; Cityway fournit encore les noms et coordonnées des arrêts et les tracés existants. Aucun changement de BDD, aucune archive horaire embarquée, aucun changement des autres réseaux.

Ce choix suit la demande explicite de l'utilisateur « comme Bus Tracker ». Il remplace la décision de ne pas intégrer ce flux décrite dans le [compte rendu précédent](../2026-09-28-idfm-loading/README.md).

## Source et interprétation

- Configuration Bus Tracker examinée : [region-idf.mjs, commit 2190186](https://github.com/kevinbioj/bus-tracker-2/blob/2190186084a8cdffd77f31af260321e1ab2b94a6/providers/gtfs/configurations/region-idf.mjs).
- Producteur : [Jouca/IDFM_GTFS-RT](https://github.com/Jouca/IDFM_GTFS-RT), flux publié pour utilisation en ligne gratuite : `http://gtfsidfm.clarifygdps.com/gtfs-rt-trips-idfm`.
- Le producteur peut reconstruire des prévisions à partir d'horaires et de retards antérieurs. Le proxy conserve les événements explicitement publiés ; il ne propage aucun retard supplémentaire et ne crée aucun horodatage d'observation GPS.
- Seules les courses `SCHEDULED` avec code IDFM canonique et jour de service valide sont retenues. Les courses `CANCELED`, parfois déduites par le producteur, ne deviennent pas des suppressions dans Bus Connect ; les événements `SKIPPED`/`NO_DATA` sont ignorés.
- Aucun code GPL de Bus Tracker n'a été copié. Le parseur utilise le paquet officiel MobilityData `gtfs-realtime-bindings@1.1.1`, licence Apache-2.0.

## Déploiement et cache

Projet dédié : `busconnect/bus-connect-idfm-api`. Déploiement **READY** : `dpl_Gjy8ESPVEohgbSgLNRkarbVEoBzx`. Endpoint public : [exemple bus 35](https://bus-connect-idfm-api.vercel.app/api/idfm/gtfs?routeId=IDFM%3AC01680).

Le serveur télécharge et indexe les lignes du flux global une fois par instance, avec regroupement des requêtes simultanées. La validité ne dépasse ni collecte + 60 s ni publication + 120 s. Le renouvellement démarre après 45 s ou 15 s avant expiration ; un échec ne prolonge pas le résultat précédent. Le CDN par URL utilise au plus 45 s, bornés par la même échéance. Le téléchargement est limité à 8 s / 32 Mio et chaque réponse de ligne à 4 Mio. Les caches mémoire sont propres à chaque instance Vercel, sans Redis ni BDD.

Le chargement en direct attend la source GTFS principale ; si une course native est exploitable, aucun appel PRIM/Transit à quota n'est nécessaire pour la timeline. Les compléments restent disponibles lorsque cette source ne suffit pas et pour l'association des favoris Cityway existants. Aucune clé fournisseur n'est envoyée dans l'app ni au producteur public.

## Timeline, véhicule et favoris

L'adaptateur natif conserve code de course, jour de service, référence d'arrêt et ordre GTFS. La direction est déterminée avec les références officielles ordonnées, sans choisir une autre course par proximité horaire. Seules les prévisions encore fraîches alimentent la timeline et le véhicule. Le dernier événement antérieur explicite d'une course active peut servir d'ancre, jusqu'à deux heures, sans conserver tout l'historique des arrêts.

L'icône représente une position estimée entre les événements publiés, avec son orientation ; elle n'est pas une observation GPS. Si le tracé Cityway ne permet pas un alignement fiable, l'estimation peut suivre une ligne approximative reliant les arrêts officiels ordonnés. Une course sans prévisions fraîches n'affiche pas de véhicule. Un badge avance/retard exige une heure planifiée du même événement : il reste absent lorsque le flux ne publie qu'une heure attendue.

Les favoris natifs conservent le code original, le jour de service et les arrêts officiels. Ils représentent une course datée ; ils ne supposent pas qu'un nouveau code d'un autre jour soit la même course récurrente. Les identifiants des favoris Cityway existants restent inchangés.

## Contrôles en production

Requêtes HTTPS effectuées le 28 septembre à **12:18:20 UTC**. Publication source : **12:17:15 UTC** ; expiration inchangée : **12:19:15 UTC**. Tous les résultats ci-dessous sont des HTTP 200, sans appel PRIM ou Transit.

| Mode et ligne | Référence | Durée proxy | Appels / courses | Ancres antérieures | Taille |
|---|---|---:|---:|---:|---:|
| Bus 35 | C01680 | 3,723 s, démarrage | 124 / 10 | 6 | 52 205 octets |
| Métro 2 | C01372 | 3,168 s, démarrage | 475 / 30 | 22 | 218 690 octets |
| RER A | C01742 | 3,035 s, démarrage | 1 480 / 96 | 11 | 664 437 octets |
| Transilien H | C01737 | 0,150 s, index présent | 512 / 55 | 2 | 228 215 octets |
| Tramway T1 | C01389 | 0,152 s, index présent | 571 / 27 | 25 | 270 731 octets |

Second appel identique bus 35 : **0,098 s, CDN HIT**, avec les mêmes `fetchedAt`/`expiresAt`. Les trois démarrages simultanés ont utilisé des instances distinctes ; H et T1 ont réutilisé un index déjà présent. Ces mesures portent sur le proxy, pas sur le temps d'ouverture complet d'un écran ni sur une garantie de latence future. Aucun ordre horaire contradictoire n'a été trouvé dans les 218 courses de cet échantillon.

## Validation hors ligne

- Serveur : **66 tests**, puis vérification TypeScript. Les cas couvrent les cinq modes, les identités officielles, les limites, la mutualisation, les erreurs, le cache anticipé et la seule ancre antérieure d'une course active.
- Présentation : **146 vérifications** dans chacun des fuseaux `Europe/Paris` et `America/Los_Angeles`.
- Régression dédiée : un identifiant d'événement stable dans une nouvelle collecte ne peut pas réactiver une ancienne heure attendue ni prolonger un ancien match expiré ; seul l'objet effectivement présent dans la collecte fraîche est accepté.
- Une pause conserve uniquement les lignes et l'identité de la course native sélectionnée, sans snapshot, match temps réel ou véhicule résiduel. Les autres courses natives sont retirées.

Compilation finale app et widget réussie (`xcodebuild`, simulateur arm64, log `/tmp/tum-idfm-gtfs-final-build.log`). Tests additionnels : pipeline 88 × 2 fuseaux, parser GTFS 80 × 2, adaptateur natif 38 × 2, géométrie 115 × 2, sélection 36 × 2, favoris/widget 100 × 2, restauration des favoris 55 et annotation 34.

Le [replay natif de production](native-replay.json), figé à l'heure de collecte sans réécrire les événements, utilise les parseurs Swift, les grilles et tracés Cityway de ce jour et le moteur de progression de production. Les positions temporelles actives obtiennent toutes une position carte : bus 35 **6/6**, métro 2 **22/22**, RER A **12/12**, H **3/3**, T1 **25/25**. Les autres courses natives sont notamment futures. Ce contrôle sur cinq lignes ne garantit pas la couverture de toutes les courses du réseau.

Version finale installée sans effacement puis lancée sur le simulateur iPhone 17 Pro Max `BBAFF7A1-6DF0-49CC-BDAC-82D7D0EADF84`, bundle `com.bustum.app`. Vérification visuelle automatisée non réalisée : la lecture d’accessibilité de Simulator a expiré. Les preuves carte/timeline ci-dessus proviennent du replay des données de production et des composants Swift.
