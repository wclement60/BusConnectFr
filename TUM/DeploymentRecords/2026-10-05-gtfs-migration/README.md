# Migration GTFS iOS et administration — 5 octobre 2026

Le moteur multi-réseaux est publié sur https://busconnect-gtfs.vercel.app et l’administration sur https://www.busconnect.fr/admin/gtfs-auto-update. Les identifiants des déploiements et des fichiers iOS contrôlés sont dans `deployment.json`.

## Fonctionnement livré

Un réseau créé dans l’administration commence désactivé. L’import doit produire un instantané valide avant son activation. Les filtres d’agences conservent les identifiants originaux. L’administration affiche version, période couverte, dernière vérification, prochaine échéance et historique. Le cron vérifie les échéances chaque minute ; STAR est réglé à six heures.

Les consommateurs iOS sont raccordés au registre commun : lignes, directions, horaires d’arrêt, timeline, cartes, itinéraires, favoris, widgets et catalogues admin. Debug et Release utilisent le serveur publié. Les versions et caches sont invalidés à l’actualisation du registre. Un réseau déjà migré ne revient pas aux anciennes tables SQL en cas d’indisponibilité ou de désactivation.

Les consignes manuelles restent séparées : annulations datées, retards, suppressions par arrêt et occurrence, départs/terminus exceptionnels. Les identifiants et comptes des utilisateurs restent conservés. Les données théoriques et temps réel utilisent le jour de service et le fuseau du réseau, avec prise en compte des heures au-delà de 24 h, des changements d’heure et des séquences commençant à 0.

Les notifications d’annulation, retard, approche, perturbation de ligne et alerte réseau ont été publiées. Les audiences des notifications manuelles valident les lignes du catalogue publié côté serveur ; les RPC v2 sont réservés au service_role. Les anciens RPC et le ciblage historique restent compatibles. Voir `notifications-rollout.json` et ses sous-reçus.

Les contraintes de clés étrangères qui exigeaient la présence des anciens GTFS ont été retirées pour les consignes et signalements concernés, en conservant les contraintes utilisateurs/réseaux et les politiques d’accès. Voir `database.json` et `manual-notifications-database.json`.

## Vérification

- Serveur GTFS : 59 tests réussis, dont registre, agences, publication atomique, filtrage des sources, calendriers et réécriture Vercel.
- Site : TypeScript global, lint ciblé et build de production réussis ; tests des proxys, catalogues et notifications manuelles réussis.
- Interface publiée : STAR actif, 151 lignes proposées ; C1 charge 215 courses datées dans l’administration des annulations/retards. La page affiche la période du 30 septembre au 18 octobre, la version publiée le 5 octobre à 14 h 53 et les vérifications toutes les 6 heures.
- Notifications : 79 tests JavaScript/Postgres sur les adaptations et migrations ; cinq fonctions actives, JWT conservé, refus 401 vérifié sans authentification. Cron 22 conservé avec son horaire, URL, JWT et timeout ; en-tête privé ajouté. Aucun envoi de test ou appel valide aux workers n’a été exécuté.
- iOS : tests du client/adaptateur, nouveaux réseaux, changements de publication, erreurs sans retour SQL, favoris, widgets, dates après minuit, DST, identifiants exacts, séquences et consignes manuelles. Les tests horaires concernés tournent en Europe/Paris et America/Los_Angeles.
- Dernières régressions : 50 contrôles de suivi favoris, 34 de prévisions, 28 événements Cityway, 32 de temps réel favoris, 24 d’identité véhicule, 34 d’écrans dans deux fuseaux, 29 de widget dans deux fuseaux, 21 de métadonnées admin dans deux fuseaux, 16 de positions approximatives dans deux fuseaux et 14 du véritable décodeur de prévisions dans deux fuseaux.
- Test Swift réel contre l’API publiée réussi : registre, manifeste, lignes, calendrier, course, passages d’arrêt, carte, correspondances et itinéraire direct. Lecture seule.

La capture `admin-published.png` montre l’état vérifié. Les résultats de compilation et de lancement sont consignés dans `validation.json`.

## Étapes de distribution et limites connues

Aucune version TestFlight/App Store n’a été envoyée. Android distribuée conserve sa source existante ; aucune table GTFS ni planification historique n’a été supprimée. Il faut migrer et distribuer les versions encore utilisées avant de retirer définitivement les imports et tables de l’ancien système. Supabase reste nécessaire aux comptes, favoris et consignes.

La création de courses spéciales et les modifications directes de l’ancien catalogue SQL (lignes, villes d’arrêt) sont explicitement bloquées pour les réseaux publiés. Elles exigent un mécanisme dédié de personnalisation des nouveaux instantanés ; les annulations/retards/suppressions et exceptions restent disponibles.

Si un producteur change ses identifiants GTFS, les anciens favoris et consignes ne sont pas remappés approximativement. Les favoris concernés peuvent devenir indisponibles et doivent être corrigés.

L’hébergement refuse explicitement les archives de plus de 64 Mio, les bases de plus de 300 Mio et les GTFS à fréquences non vides. Les instantanés précédents restent conservés si un import échoue. Aucun nettoyage automatique du stockage Blob n’est installé ; un démarrage à froid de STAR transfère environ 220 Mio vers la Function. Ces coûts restent à mesurer sur l’usage réel.
