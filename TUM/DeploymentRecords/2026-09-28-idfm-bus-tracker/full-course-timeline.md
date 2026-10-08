# Arrêts passés et icône dans la timeline IDFM

Correctif du 28 septembre 2026. Déploiement du service dédié : **dpl_A5mqoSPXS76CucmJevmyTYGKTiMC**, READY, alias `https://bus-connect-idfm-api.vercel.app`. Aucune modification de BDD ni des autres réseaux.

## Origine des trajets tronqués

Le proxy ne conservait que les prévisions proches et le dernier événement passé utile pour situer le véhicule. L'adaptateur natif reconstruisait alors toute la liste des arrêts à partir de cette seule fenêtre. Le métro 2 de la capture pouvait ainsi commencer à Courcelles, alors que le producteur publiait le début du trajet.

Le proxy fournit maintenant un champ additif `history`, distinct de `calls`. Il contient les événements passés explicitement publiés pour la même course et le même jour, jusqu'à six heures, avec `monitored:false`. Les limites de taille, les identifiants, la validation des dates et les règles d'expiration du temps réel restent appliqués. Les anciennes versions de l'app peuvent ignorer ce nouveau champ.

Le client construit les arrêts et le tracé avec les prévisions actuelles et cet historique. Le cache mémoire conserve aussi les événements déjà reçus lorsqu'ils disparaissent des réponses suivantes : 32 lignes, 4 096 événements par ligne, 20 000 au total, avec éviction. L'historique ne devient jamais une prévision fraîche, une observation GPS ou un retard fictif. Les heures passées restent visibles en gris ; une heure attendue sans référence théorique n'est pas transformée en horaire théorique.

Les favoris utilisent les références d'arrêt et ordres originaux de toute la course, y compris pour un embarquement déjà passé.

## Icône sur la ligne verticale

La carte et la timeline partagent le même calcul de progression, avec les mêmes arrêts et la même pause visuelle. Le rail est actualisé toutes les 12 secondes et vérifie localement l'expiration chaque seconde, sans appel API supplémentaire. Il n'active pas le mode GPS ni les distances en mètres/kilomètres.

L'ajout tardif d'arrêts au début de la course recalcule immédiatement les indices. Un appui sur l'icône cible l'ordre exact du prochain arrêt, afin de distinguer deux passages au même arrêt dans une boucle.

## Vérification de production

Trois requêtes publiques à 16:30 UTC, toutes HTTP 200 :

- Métro 2 : 576 passages actuels et 352 historiques ; **37/37 courses encore actives** commencent à l'ordre 1. Deux courses terminées restent uniquement dans la fenêtre récente.
- Bus 35 : 113 passages actuels et 57 historiques ; **10/10** depuis l'origine.
- Tram T1 : 663 passages actuels et 558 historiques ; **33/33** depuis l'origine.

Ces premières requêtes ont pris entre 4,36 et 7,18 secondes. Ce sont des mesures du proxy à cet instant, pas une garantie de chargement instantané. L'historique est exclusivement passé, jamais marqué temps réel, sans doublon avec les passages actuels.

## Limite conservée explicitement

Certaines courses RER/Transilien arrivent déjà tronquées depuis le producteur. Les arrêts jamais reçus ne peuvent pas être récupérés par ce correctif à la première ouverture. Le cache préserve ensuite les événements réellement reçus. Aucun trajet voisin n'est choisi par ressemblance horaire pour inventer le préfixe manquant.

L'API interne Bus Tracker sert également un suffixe de passages et la lecture publique testée répond 403 ; aucun contournement n'a été tenté. Aucun appel Navitia n'a été effectué. Une restitution universelle dès la première ouverture nécessiterait une source théorique complète reliée par identifiant exact, avec préparation serveur adaptée ; le fichier régional de 138 Mo n'est pas téléchargé par l'app.

## Validation du client

Compilation app et widget réussie : `/tmp/tum-idfm-full-course-final-build.log`.

- Interface : 157 vérifications ×2 fuseaux ; sélection : 36 ×2.
- Rail : 40 ×2, dont cadence, expiration, préfixe historique et arrêt répété.
- Carte : 38 assertions d'annotation ; géométrie : 120 ×2.
- Favoris : 58, dont embarquement historique.
- Parseur/cache : 107 ×2 ; adaptateur natif : 66 ×2, avec replay de cinq modes ; pipeline/assemblage des réponses : 98 ×2.

Le [replay natif](history-native-replay.json) vérifie la chaîne Swift réelle : bus 35, 12 passages frais et 5 historiques donnent 17 arrêts ; métro 2, 14 + 11 donnent 25 arrêts ; T1, 10 + 27 donnent 37 arrêts. Chaque cellule historique reste sans `realDate`, chaque association temps réel contient uniquement les appels frais.

Version finale installée sans effacement puis lancée sur le simulateur iPhone 17 Pro Max `BBAFF7A1-6DF0-49CC-BDAC-82D7D0EADF84`, bundle `com.bustum.app`.

Les contrôles reposent sur les composants Swift et les réponses publiques ; aucune validation visuelle automatisée n'est revendiquée.
