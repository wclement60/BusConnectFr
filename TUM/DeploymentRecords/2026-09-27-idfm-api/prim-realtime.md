# Temps réel PRIM — déploiement du 27 septembre 2026

## Déploiement

- Projet Vercel : `busconnect/bus-connect-idfm-api`, indépendant du site principal.
- Endpoint : [bus-connect-idfm-api.vercel.app/api/idfm/realtime](https://bus-connect-idfm-api.vercel.app/api/idfm/realtime).
- Déploiement de production : `dpl_Fn7FV5vd6ca526YaweE2GtgpJ7vJ`.
- Source : [`Server/idfm-prim-proxy`](../../Server/idfm-prim-proxy/README.md), fonction Node.js 24.
- Secret sensible de production : `PRIM_API_KEY`, utilisé uniquement côté serveur. Aucune valeur de secret n'est enregistrée dans ce compte rendu, les sources ou le bundle iOS.

La création du projet dédié, la configuration du secret et le déploiement ont été autorisés. Aucune table, migration, import transport ou écriture en BDD n'a été nécessaire. Le site principal n'a pas été redéployé ; le premier brouillon de proxy ajouté à son checkout a été retiré sans modifier ses changements préexistants.

## Contrat et consommation

Le proxy expose deux appels GET : `mode=stop&stopRef=STIF:StopPoint:Q:…:` (ou `STIF:StopArea:SP:…:`) et `mode=line&lineRef=STIF:Line::C…:`. La réponse contient `fetchedAt`, `expiresAt` et le JSON SIRI brut dans `siri`. Les cibles PRIM sont fixes : `marketplace/stop-monitoring` et `marketplace/requete-ligne`. Le mode arrêt accepte un `lineRef` facultatif pour le filtrage côté client ; il ne multiplie pas les entrées du cache d'arrêt.

Le quota observé dans les en-têtes PRIM est de **1 000 appels par jour**. Le cache mémoire conserve les réponses 30 secondes par arrêt et 60 secondes par ligne ; les requêtes simultanées identiques sont regroupées. Les limites de concurrence et de fréquence ainsi que le cache sont **par instance**, sans compteur partagé entre instances ou redémarrages. Une limite globale de plateforme ou un quota adapté reste nécessaire pour supporter une utilisation publique importante.

Les en-têtes de quota épuisé et `Retry-After` suspendent les nouveaux appels pendant la durée annoncée, bornée à 24 heures. Les erreurs ne prolongent pas les réponses expirées. Les appels amont expirent après huit secondes ; les réponses sont limitées à 2 Mio par arrêt et 4 Mio par ligne. Aucun secret ni diagnostic amont n'est renvoyé au client.

## Affichage dans l'app et le widget

- **Horaires d'arrêt** : passages PRIM récents de l'arrêt, avec filtrage de ligne lorsque nécessaire. Les identifiants officiels de quai ou de station proviennent des métadonnées API ; un ID physique Cityway n'est pas converti arbitrairement en référence PRIM.
- **Cartes de ligne et trajets favoris** : une course PRIM est associée à une course Cityway seulement si au moins deux arrêts distincts concordent avec leurs heures théoriques `aimed`, à la précision publiée par Cityway (minute ou seconde). Une correspondance ambiguë est refusée. Les arrivées, départs et répétitions d'arrêts restent distincts.
- **Repli dans l'app** : si PRIM est vide, indisponible, expiré ou impossible à associer avec certitude, les horaires théoriques restent affichés. Les noms ou une simple proximité horaire ne suffisent pas à annoncer du temps réel.
- **Widget d'arrêt** : affiche les passages PRIM valides, puis les masque à leur expiration. Il ne recharge pas automatiquement une grille théorique IDFM ; si aucun passage valide ne reste, il propose d'ouvrir les horaires dans l'app. La fréquence effective des rafraîchissements dépend de WidgetKit.

Les prévisions et annulations explicites ne créent aucune position GPS. Les notifications d'approche IDFM restent désactivées. La carte peut afficher une position estimée, distincte du suivi GPS (voir ci-dessous). La disponibilité du temps réel dépend des données de l'opérateur et de la précision des horaires publiés ; le rapprochement strict peut conserver le théorique pour une course dont les horaires ne concordent pas exactement.

Le client vérifie l'expiration de l'enveloppe et l'âge des données SIRI, limité à 120 secondes. Une avance d'horloge maximale d'une seconde est tolérée uniquement pour `fetchedAt`, après observation d'environ 0,17 seconde de décalage entre le serveur et le Mac. L'horodatage opérateur `sourceRecordedAt` reste strict : aucune date future ni donnée trop ancienne n'est acceptée.

## Validation

- Proxy : 15 tests hors ligne passants et vérification TypeScript réussie.
- Catalogue transport : 107 contrôles passants.
- Fournisseur PRIM : 60 contrôles passants, comprenant les bornes de fraîcheur et la tolérance d'horloge limitée à l'enveloppe.
- Affichage des arrêts/cartes : 69 contrôles dans chacun des fuseaux Europe/Paris et America/Los_Angeles.
- Favoris/widget : 46 contrôles dans chacun de ces deux fuseaux ; les 57 contrôles existants d'identité Cityway restent passants.
- Compilation Xcode finale de l'app et du widget réussie, puis installation et lancement dans le simulateur iPhone 17 Pro Max.
- Vérification des sources et du bundle : la clé PRIM en est absente. Les fichiers temporaires locaux contenant le secret ont été supprimés ; le secret sensible de production est conservé côté Vercel.

Un contrôle Swift contre l'endpoint de production a reçu 456 passages RER A, dont 63 encore frais au moment du contrôle, en 0,863 seconde. L'arrêt Bérault a renvoyé une réponse 200 vide valide en 0,226 seconde. Ces observations vérifient le contrat déployé à un instant donné ; elles ne garantissent ni la disponibilité des prochains passages ni la latence future.

Les commandes hors ligne sont listées dans le [compte rendu principal](README.md) et le [README du proxy](../../Server/idfm-prim-proxy/README.md). Le contrôle en ligne `Tests/run_idfm_prim_live_check.py` consomme le quota du service ; il est distinct des tests de régression.

## Correction de la correspondance RER A

La capture de 05:07 a révélé deux différences entre les flux, absentes des premières fixtures : les grilles RER Cityway utilisent des codes de station `IDFM:monomodalStopPlace:…`, et tronquent les horaires à la minute. Le client traduit désormais ces codes explicites en références PRIM `STIF:StopArea:SP:…:`. Une heure Cityway `05:14:00` correspond à l'événement PRIM `05:14:10` publié dans cette minute ; une grille qui conserve les secondes continue de les vérifier. Les prévisions conservent leurs secondes pour l'affichage et le calcul du retard.

Les règles d'unicité, de plusieurs arrêts concordants et de fraîcheur restent appliquées. Le pied de carte distingue le chargement initial, les prévisions disponibles et le repli théorique lorsque le temps réel de la course est indisponible. Le renouvellement Supabase de la session utilisateur est indépendant des requêtes PRIM publiques.

La régression de la capture charge les deux vrais formats Cityway et PRIM : la course `126665940` reçoit ses 16 prévisions et les autres courses restent exclues. Les neuf contrôles de ce pipeline passent dans les fuseaux Europe/Paris et America/Los_Angeles (`Tests/run_idfm_prim_matching_tests.py`). Le rapprochement des 418 courses réelles prend environ 2,4 ms en compilation Debug après indexation des références, contre environ 900 ms avant correction.

Validation finale dans le simulateur après compilation app et widget réussie : la carte RER A affiche « Prévisions en temps réel » et les prévisions de Charles-de-Gaulle–Étoile, Auber, Châtelet, Gare de Lyon, Nation et Vincennes. Le RER B affiche également le retard observé de +6 min à Aulnay-sous-Bois et Sevran-Beaudottes avec horaire théorique barré. Ces constats visuels portent sur les données reçues lors du test, pas sur une garantie de couverture permanente.

Cohérence des badges de la carte : le décalage affiché compare les minutes des deux horaires visibles, comme dans les favoris. Ainsi 05:23 → 05:26 donne +3 min et 05:25 → 05:27 donne +2 min. La même règle s’applique aux avances : 05:26 → 05:25 donne −1 min affiché, même si les instants PRIM précis ne diffèrent que de quelques secondes. Des minutes affichées identiques donnent zéro et une heure verte, indépendamment de la présence de GPS. Les instants complets PRIM, la correspondance des courses et les calculs de progression restent inchangés ; le badge seul représente l’écart entre les heures visibles. Le calcul garde les dates et offsets pour les passages de minuit et changements d’heure.

## Véhicule estimé sur la carte

Les réponses métro 1 et RER A inspectées le 27 septembre à 05:29 ne contenaient ni coordonnées de véhicule ni cap mesuré. L'icône ajoutée représente donc une estimation sur le tracé Cityway de la course sélectionnée, avec une description accessible. À la demande de l'utilisateur, seule l'icône du mode (métro, train/RER, tram ou bus) et sa flèche sont visibles, sans texte en dessous. Une seule annotation est conservée pour la course sélectionnée ; changer de course retire l'ancienne. Cette présentation concerne uniquement IDFM.

Présentation sans texte vérifiée à 15:34 dans le simulateur sur le métro 2 : une seule icône avec sa flèche, centrée sur le tracé. Les 31 contrôles existants du marqueur et la compilation app/widget passent ; la version est installée dans le simulateur. Le composant des véhicules des autres réseaux n'a pas été modifié.

Le moteur interpole entre le départ d'un arrêt et l'arrivée au suivant, et reste immobile pendant l'intervalle arrivée–départ lorsqu'il est publié. Il conserve les dates complètes et les occurrences d'arrêts. Il utilise uniquement les prévisions fraîches d'une course déjà associée sans ambiguïté ; leur absence complète permet le repli théorique, décrit comme tel par VoiceOver. Lorsque PRIM a retiré les arrêts passés, l'approche du premier arrêt encore prévu peut être estimée sur le seul segment immédiatement précédent, avec sa durée théorique et l'heure PRIM d'arrivée. Ce calcul reste réservé au marqueur : il ne crée ni prévision, ni retard, ni position GPS dans la timeline. Des prévisions contradictoires, un appel antérieur écarté, une course annulée, un intervalle incohérent ou un tracé inexploitable restent rejetés ; aucune extrapolation n'est faite avant ou après le parcours.

La coordonnée suit la distance parcourue sur la polyline orientée, jamais une droite entre deux positions. Le cap provient de la tangente locale du tracé sur 20 mètres et se lisse par le plus court angle, y compris autour de 360°. Le plan de la course est recalculé lorsque ses données changent ; la carte l'échantillonne localement à 15 images par seconde, sans invalider la liste des horaires ni augmenter les appels réseau. L'animation s'arrête lorsque la carte quitte la fenêtre ou que l'app devient inactive. L'annotation est séparée des véhicules GPS, du stockage de leurs positions, des informations de flotte et des notifications d'approche.

Validation géométrique sur la course réelle RER A `126665940` Cergy-le-Haut → Torcy : 25 arrêts, 25 abscisses sur le tracé et 24 segments estimables ; écart moyen des arrêts au tracé de 11,4 m. Les tests couvrent aussi les virages, l'inversion du sens, les boucles, l'attente en station, minuit, les données périmées et les annulations.

La capture de 15:45 a permis de reproduire l'absence d'icône sur la course RER A `126416278` vers Cergy. La réponse de 15:47:07 ne contient plus que six prévisions, à partir de Ville, et aucun appel à l'arrêt précédent. Le tracé de cette course est valide (29 rangées de passage, aucune abscisse manquante, écart moyen de 10,54 m). Après correction de l'approche du premier arrêt prévu, la régression avec les données publiques réduites place l'icône sur Maisons-Laffitte → Ville à 15:47:07, puis à Ville pendant l'attente à 15:47:50. Les suites passent avec 48 contrôles temporels et 72 contrôles géométriques dans chacun des fuseaux Paris et Los Angeles, ainsi que 31 contrôles de cycle de vie du marqueur. L'icône reste unique, sans texte visible, et les autres réseaux conservent leur traitement.

Compilation app/widget réussie et contrôle visuel après installation à 15:53 : le RER A vers Cergy affiche une seule icône train avec flèche, sans texte dessous, simultanément aux prévisions de Neuville–Université et aux badges +1 min à Préfecture, Saint-Christophe et le Haut. L'encart « Prochains passages » est absent. Les 82 contrôles de présentation PRIM et 30 contrôles de sélection automatique passent dans les deux fuseaux.

Le plan conserve également la journée sélectionnée dans le fuseau Paris : chaque échantillon vérifie sa borne de fin exclusive, y compris lors d'une reprise après minuit ou d'une journée de 25 heures. Validation : 33 contrôles temporels et 72 contrôles géométriques dans chacun des fuseaux Paris et Los Angeles, 31 contrôles du marqueur et de son cycle de vie, ainsi que les 69 contrôles existants de présentation PRIM dans chaque fuseau. La compilation finale app et widget est réussie.

La version a été installée et lancée sur le simulateur iPhone 17 Pro Max. Le contrôle visuel du mouvement n'a pas pu être confirmé pendant cette passe : les requêtes de grilles Cityway ont expiré à 18 secondes dans l'app, avant publication des arrêts et du tracé, puis la navigation a changé pendant le contrôle. Un appel isolé de la même grille RER A a ensuite répondu 200 en 11,38 secondes. Les tests automatisés valident le moteur et le cycle de vie ; ils ne remplacent pas cette observation visuelle encore non réalisée.

## Métro : prochains passages indépendants de la course

### Bus 35 : prévisions disponibles sans association au trajet

**Règle mise à jour à la demande de l'utilisateur : aucune icône de véhicule IDFM sans temps réel frais associé à la course affichée.** Le modèle de carte exige désormais des appels PRIM associés, et l'échantillonnage du mouvement refuse toute position de base `.timetable`. Le contrôleur retire aussi une ancienne annotation dès que sa position n'est plus fondée sur les prévisions. L'expiration est contrôlée pendant l'animation, même avant la prochaine mise à jour de la vue. L'approche RER calculée à partir d'une prévision fraîche reste disponible ; aucun trajet purement théorique ne crée de marqueur. Les descriptions ci-dessous de l'icône théorique correspondent à l'état précédent.

Validation de cette règle : 34 contrôles du marqueur, 48 contrôles temporels et 102 contrôles géométriques (ces deux dernières suites dans Paris et Los Angeles). Compilation app/widget réussie. Contrôle visuel du bus 35 vers Gare du Nord à 16:23 : timeline théorique, tracé et arrêts présents, aucune icône de véhicule sur la carte.

Le contrôle de `IDFM:C01680` à 16:12:47 le 27 septembre a reçu 60 passages PRIM, dont 47 encore frais, sans aucun horaire `AimedArrivalTime` ou `AimedDepartureTime`. La grille Cityway de la capture est la course `126646123` (Place de la Chapelle 16:12, Gare du Nord 16:18). Les identifiants PRIM `MeC_Bus_PC:VehicleJourney::20260927.…` ne correspondent pas à cet entier dans les données reçues. Les prévisions à un même quai ne prouvent donc pas qu'il s'agit de cette course ; aucune association par proximité horaire ni aucun retard fictif n'est ajouté.

Le pied de carte distingue désormais « Temps réel non associé à ce trajet » d'une véritable absence de prévisions : ce statut exige une prévision future fraîche sur la ligne et une référence officielle d'arrêt de la course sélectionnée. Il ne colore pas la timeline en temps réel. L'icône reste une estimation calculée à partir des horaires quand aucune course PRIM n'est associée, sans texte sous l'icône conformément à la demande. Les prévisions individuelles restent consultables en ouvrant l'arrêt.

Une erreur transitoire de rafraîchissement conserve le dernier snapshot seulement jusqu'à son expiration d'origine ; les horodatages source restent vérifiés. Aucun appel supplémentaire, changement de BDD, modification des autres réseaux ou assouplissement du rapprochement de courses. Les réponses publiques réduites du bus 35 sont conservées dans `Tests/Fixtures` pour reproduire cette limite.

Validation : 111 contrôles de présentation et 14 contrôles des réponses réelles RER A/bus 35 passent dans chacun des fuseaux Paris et Los Angeles. Compilation app/widget réussie. Installation et contrôle visuel à 16:19 sur le bus 35 vers Gare du Nord : icône estimée unique et pied « Horaires théoriques / Temps réel non associé à ce trajet », sans faux badge de retard ni encart supplémentaire.

Le contrôle du métro 2 (`IDFM:C01372`) à 15:16 le 27 septembre a reçu une réponse HTTP 200 avec 195 passages, sans aucun `AimedArrivalTime` ni `AimedDepartureTime`. Les prévisions existaient donc, mais ne pouvaient pas être associées sans ambiguïté à une course théorique Cityway. Les 25 quais du sens Nation → Porte Dauphine ont une correspondance officielle exacte entre leurs codes Cityway et les références PRIM.

L'encart « Prochains passages », ajouté lors du premier contrôle, a ensuite été retiré à la demande de l'utilisateur, avec son cache de présentation et son statut dans le pied de carte. Les prochains passages restent disponibles dans l'écran d'horaires de l'arrêt. La timeline et son statut concernent uniquement la course sélectionnée ; une prévision reçue pour l'arrêt ne suffit pas à annoncer du temps réel pour cette course. Les descriptions des contrôles de l'encart ci-dessous sont historiques.

Le filtrage vérifie la ligne et le quai ou la station officiels, la fraîcheur de l'enveloppe et de la source, et une heure prévue qui n'est pas passée. Une observation récente peut encore contenir un ancien passage : sa note « à quai » ne suffit donc pas à le considérer actuel. Les copies contradictoires de même fraîcheur sont écartées. Aucune prévision attendue seule ne sert à inventer un retard, une identité de course ou une position de véhicule.

Une fois la course identifiée par la signature théorique concordante de plusieurs arrêts, ses autres prévisions sans `Aimed…` sont également conservées lorsque leur référence officielle correspond à une seule occurrence d'arrêt. Elles alimentent alors la timeline : heure prévue, heure théorique barrée si différente, badge positif rouge ou négatif orange calculé entre les minutes affichées. Les occurrences ambiguës sur une boucle et les copies contradictoires restent exclues ; une prévision supplémentaire ne remplace pas un arrêt déjà identifié par son horaire théorique. Cela ne rend pas associables les courses du métro 2 dépourvues de toute signature théorique : leurs prochains passages restent indépendants de la course et ne permettent pas de calculer son retard.

Validation de cet enrichissement : 78 contrôles fournisseur, 82 contrôles de présentation dans chacun des fuseaux Paris et Los Angeles (dont le pipeline matcher → timeline → décalage de −2, 0 et +3 minutes après minuit et l'expiration), 46 contrôles favoris/widget et 72 contrôles de géométrie dans chacun de ces fuseaux. Compilation app/widget réussie puis installation et lancement dans le simulateur. Aucun appel API supplémentaire n'est introduit.

Le choix automatique IDFM n'applique plus la marge théorique de 20 minutes qui sélectionnait à 15:15 une course terminée à 14:56. Une prolongation n'est admise que sur une prévision de terminus fraîche et associée à cette course. La boucle PRIM réévalue la sélection automatiquement après la fin d'une course ; Précédent/Suivant, les trajets ouverts explicitement et les dates/heures choisies restent prioritaires. Une course terminée est indiquée comme telle.

Validation : 35 contrôles de sélection des passages, 16 contrôles de présentation et 31 contrôles de sélection automatique des courses passent dans chacun des fuseaux Europe/Paris et America/Los_Angeles. Les suites existantes du fournisseur PRIM (60), de présentation (69 par fuseau) et des favoris/widget (46 par fuseau) restent passantes. Compilation finale de l'app et du widget réussie, installation et lancement dans le simulateur iPhone 17 Pro Max.

Contrôle visuel à 15:28 : sur le métro 2 vers Porte Dauphine, l'encart affiche deux passages PRIM à 15:32 et 15:34 avec leur destination et le libellé « À cet arrêt, maintenant ». Le pied de carte indique « Horaires de cette course / Temps réel à cet arrêt » et la course affichée est encore en cours. L'icône métro et son libellé « Position théorique » sont également visibles sur le tracé ; cette observation confirme leur affichage, sans constituer un contrôle du mouvement sur plusieurs images. Aucun déploiement serveur ni changement de BDD n'a été nécessaire pour cette correction.
