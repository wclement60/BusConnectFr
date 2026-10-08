# IDFM : cadence des icônes et affichage des prévisions

Correctif du 28 septembre 2026, limité au client IDFM. Le service Vercel, les clés, les favoris et la BDD ne changent pas.

## Carte et horaires

- Une seule icône par course, déplacée toutes les **12 secondes**. Un contrôle local chaque seconde retire l'icône si les prévisions expirent ; ce contrôle ne fait aucun appel API. Une nouvelle course apparaît immédiatement. Un renouvellement des prévisions de la même course ne réinitialise pas la cadence.
- Les intervalles arrivée/départ publiés déterminent les arrêts du véhicule. Lorsque ces deux heures sont identiques, une pause visuelle peut occuper au plus 12 secondes et 25 % du trajet depuis l'arrêt précédent, à condition que ce trajet dure au moins 24 secondes. Cette convention d'estimation ne modifie aucune heure, aucun retard et aucun événement reçu.
- Le repli géométrique IDFM s'applique aussi aux courses associées à Cityway, auparavant exclues. Un tracé complet est préféré ; sinon les coordonnées ordonnées des arrêts définissent une approximation. L'icône représente toujours une estimation issue des prévisions, pas une position GPS.
- Une prévision fraîche sans différence calculable apparaît en vert. Les retards restent rouges et les avances orange. Un badge exige une heure théorique de comparaison ; l'absence de cette heure ne devient pas un retard nul.

## Chargement

`IDFMRealtimeService` prépare les associations et les courses natives sur son acteur, puis publie le résultat préparé à l'interface. La réponse GTFS peut être affichée avant la résolution lente d'identité Cityway. Les réponses couvrant déjà la course native sélectionnée n'ajoutent pas de demande PRIM/Transit.

L'interface ne recalcule plus la préparation au retour de la requête. La génération, la version de grille et le jour chargé sont contrôlés avant publication. Les règles de fraîcheur et les identités exactes sont conservées.

Profil hors ligne sur le même échantillon RER A de 1 480 appels, dix passages en configuration Debug : décodage d'environ 142 à 104 ms, adaptation d'environ 49 à 20 ms ; quatre adaptations remplacées par une. Ces valeurs mesurent le traitement local, pas une garantie de latence réseau.

## Vérifications

- Interface : 157 vérifications dans chacun des fuseaux Europe/Paris et America/Los_Angeles ; sélection de course : 36 × 2.
- Pipeline : 95 × 2 ; décodage GTFS : 84 × 2 ; adaptation native : 38 × 2.
- Progression et pauses : 72 × 2 ; géométrie : 120 × 2 ; annotation et cadence : 38.
- Favoris/widget : 100 × 2 ; restauration d'un favori : 55.

Relecture des données RER B collectées à **12:36:48 UTC**, sans réécriture des heures : 79 courses natives, 14 positions temporelles calculables. L'ancien choix de géométrie affichait 11 icônes ; le repli IDFM complet en affiche **14 sur 14**. Les autres courses ne sont pas toutes en circulation à cet instant. Cet échantillon ne garantit pas la disponibilité de chaque course du réseau.

Une hypothèse supplémentaire concernant une ancienne enveloppe sans ancre passée a été écartée : le serveur actuel marque déjà cette ancre. Aucun assouplissement de validité des appels n'est ajouté pour ce cas.

Compilation finale app/widget réussie : `/tmp/tum-idfm-marker-cadence-final-build.log`. Installation sans effacement et lancement réussis sur le simulateur iPhone 17 Pro Max `BBAFF7A1-6DF0-49CC-BDAC-82D7D0EADF84`, bundle `com.bustum.app`. Les contrôles de carte reposent sur le replay des composants Swift et les tests d'annotation ; aucune validation visuelle automatisée n'est revendiquée.

## Animation fluide rétablie

À la demande suivante, chaque déplacement entre deux positions espacées de 12 secondes est animé pendant 1,2 seconde, sur la carte et sur le rail vertical IDFM. La carte interpole les abscisses du tracé, plutôt que les coordonnées latitude/longitude, afin de suivre les virages et les passages répétés. L'orientation tourne progressivement par le chemin angulaire le plus court.

Le lien de rafraîchissement d'écran n'existe que pendant la transition. Il est arrêté à la fin, à l'expiration des données, quand la carte est masquée ou quand la course change. Un changement de tracé ou de préfixe historique replace directement l'icône dans le nouveau repère. Aucun appel réseau supplémentaire n'est ajouté.

Validation : 135 contrôles géométriques et 40 de timeline dans chacun des deux fuseaux, puis 43 assertions exécutant les méthodes du coordinateur avec le calcul de glissement et le vrai index de tracé. Compilation app/widget réussie (`/tmp/tum-idfm-smooth-animation-final-build.log`) ; version installée et relancée dans le simulateur existant.
