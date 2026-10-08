# Île-de-France Mobilités via Oise Mobilité

Intégration dans l'app iOS et le widget : référentiel et horaires théoriques via Oise Mobilité, prochains passages temps réel via PRIM et un proxy serveur dédié. Aucun import transport ni changement de BDD.

- Réseau `IDFM` ajouté au catalogue de l'app et aux sélecteurs de favoris.
- Catalogue `GetLines/json?OperatorIds=47`, cache local et filtres Métro, RER, Transilien, Tramway, Bus, Autres.
- Noms complets et directions issus de `LineDirections.Name` du catalogue, avec cache version 2. Les destinations des courses utilisent leur dernier arrêt desservi pour éviter les codes mission RER/Transilien. La recherche ouvre les directions IDFM via l'API.
- Identité des lignes : Code complet `IDFM:C…`, jamais le numéro affiché. Résolution du LineId numérique depuis un catalogue récent ou validation ciblée du couple code + ID par `GetLinesDetails`.
- Horaires théoriques via Cityway, journées complètes vérifiées, dates Europe/Paris et passages après minuit.
- Les lignes consécutives représentant le même arrêt IDFM sont réunies en un passage, en conservant l'arrivée et le départ. Les retours à une station après d'autres arrêts restent distincts, comme les quais d'identifiants différents.
- Une réponse Cityway HTTP 204 signifie une grille vide pour le sens demandé (cas de la ligne U Paris-Saclay vers Les Vignes). Elle ne bloque plus les courses publiées dans l'autre sens. Les réponses 200 malformées, les pannes et les réponses incomplètes restent rejetées.
- Le double toucher d'un arrêt sur la carte transmet son ID physique Cityway aux horaires d'arrêt IDFM (Bérault : `32121`), et non son code public (`IDFM:22105`) ou l'ID logique de la station. Les autres réseaux conservent leurs identifiants habituels.
- Favoris réseaux, lignes, arrêts et trajets : tables utilisateur existantes conservées. Réouverture IDFM via API, sans tables GTFS. Les trajets sont revalidés par sens, arrêts et horaires.
- Les favoris IDFM affichent les métadonnées du catalogue et de Cityway : noms complets, couleurs, modes, directions et noms/villes des arrêts. L'enrichissement d'un arrêt ne réintroduit pas un favori supprimé pendant la requête et conserve les informations connues si l'API est indisponible.
- Les badges de ligne IDFM affichent le pictogramme du mode à côté du numéro, sans préfixe textuel « Métro », « RER », « Train », « Tram » ou « Bus ». Le mode vient du catalogue et reste annoncé par VoiceOver. Cet affichage s'applique aux listes, directions, recherche, en-tête de carte, favoris enrichis et départs d'arrêt. Les numéros API, identifiants, favoris persistés et badges des autres réseaux restent inchangés ; aucune requête supplémentaire n'est nécessaire.
- Logo fourni par l'utilisateur : [SVG Wikimedia](https://upload.wikimedia.org/wikipedia/fr/c/ce/IdFMobilit%C3%A9s.svg), conservé dans `Logos/networks/idfm.svg` et rendu sans modification graphique en `idfm.png` transparent de 1 536 × 358 pixels pour le lecteur de logos iOS. Les ressources sont embarquées dans l'app et le widget, sans modification du catalogue en BDD.
- Temps réel PRIM intégré aux horaires d'arrêt, aux cartes de ligne, aux trajets favoris et au widget d'arrêt. Les cartes et trajets favoris n'appliquent une prévision qu'après correspondance non ambiguë sur au moins deux arrêts distincts et leurs heures théoriques, à la précision publiée par Cityway (minute ou seconde). Les horaires théoriques restent le repli dans l'app ; le widget masque les prévisions expirées et propose d'ouvrir les horaires dans l'app s'il n'a plus de passage valide.
- Aucun suivi GPS ni notification d'approche IDFM n'est activé. Les messages administrés et les mouvements sociaux restent compatibles avec IDFM. Les annulations de courses ne sont affichées que lorsqu'elles sont explicitement publiées et associées sans ambiguïté.
- La carte IDFM affiche une seule icône mobile pour la course sélectionnée (métro, train/RER, tram ou bus), avec sa flèche de cap, sans texte sous le véhicule. La description VoiceOver distingue l'estimation à partir des prévisions PRIM fraîches de celle fondée sur les horaires théoriques. Le cap suit les virages et le sens de la course ; cette animation locale ne produit aucune donnée GPS ni requête API supplémentaire.

## Complément Transit

Le complément Transit est déployé sur le même service dédié pour les timelines et trajets favoris IDFM. Il conserve les courses déjà associées via PRIM et utilise la même logique pour tous les modes. La couverture de chaque course reste soumise à la cohérence des sources et aux quotas. Voir le [compte rendu Transit](transit-realtime.md) pour le contrat, les limites et les vérifications.

## Temps réel PRIM déployé

Le proxy [bus-connect-idfm-api.vercel.app/api/idfm/realtime](https://bus-connect-idfm-api.vercel.app/api/idfm/realtime) est déployé sur le projet Vercel `busconnect/bus-connect-idfm-api`. La clé PRIM reste dans un secret serveur sensible ; l'app et le widget ne la contiennent pas. Le site principal n'a pas été redéployé et aucune BDD n'a été modifiée.

Le quota observé est de 1 000 appels PRIM par jour. Le cache mémoire dure 30 secondes par arrêt et 60 secondes par ligne, avec regroupement des requêtes simultanées identiques. Ce cache et les limites de concurrence s'appliquent par instance Vercel : ils ne constituent pas un compteur de quota global. Les réponses expirées ne sont jamais servies comme temps réel après une panne ou un épuisement du quota.

Le [compte rendu PRIM](prim-realtime.md) précise le contrat, la fraîcheur, les limites du rapprochement et les résultats de validation.

## Chargement IDFM

- Le catalogue local s'affiche avant le rafraîchissement réseau dans les lignes, la recherche d'accueil et l'ajout d'un trajet favori. Les favoris du compte se chargent parallèlement ; une panne de rafraîchissement ne masque pas les lignes déjà affichées.
- `Data/idfm-lines.json` est un instantané public réduit de 2 018 lignes, capturé le 27 septembre 2026 à 02:01:13 UTC depuis `GetLines/json?OperatorIds=47`, inclus dans l'app et le widget. Le disque est prioritaire lorsqu'il contient un catalogue récent. La date de capture est conservée : afficher un instantané ne renouvelle jamais la validité d'un identifiant.
- Au-delà de six heures, ouvrir une ligne connue valide uniquement son code et son ID avec `GetLinesDetails`, sans attendre le catalogue complet. Une réponse qui désigne une autre ligne est refusée. Le rafraîchissement global et les validations simultanées d'une même ligne sont mutualisés.
- Les filtres, recherches et groupes de favoris IDFM utilisent un index préparé au changement du catalogue, au lieu de recalculer les groupes à chaque rendu.
- Seule la ligne touchée est préchargée pendant le choix du sens. Les horaires théoriques restent en mémoire quinze minutes, avec huit ensembles ligne/jour et trente-deux grilles de sens conservés après chargement. Un changement de date réutilise le cache correspondant ; le bouton d'actualisation force les nouvelles requêtes. Les quatre grilles jour/veille et aller/retour restent vérifiées avant publication.
- Les mêmes dates répétées dans une grille IDFM sont analysées et formatées une seule fois par chargement. Les arrivées, départs, boucles et horaires après minuit sont préservés.

Mesures locales du 27 septembre 2026, à distinguer du temps total d'ouverture sur un iPhone : l'API du catalogue a répondu en 25,9–28,1 s, contre environ 70 ms pour lire et préparer l'instantané en compilation optimisée (163 ms en Debug), sans appel réseau. Une validation ciblée a répondu en 181 ms. Sur les grilles complètes des métros 1 et 4, le traitement hors réseau des horaires de favoris passe de 3,9–4 s à 0,18–0,23 s ; celui d'une grille de carte passe d'environ 400 ms à 130–155 ms. Les nombres de courses et passages ainsi que leurs heures restent identiques. Ces mesures ne garantissent pas la latence future de Cityway.

## Vérification BDD

Les définitions des quatre tables `favorite_networks`, `favorite_lines`, `favorite_stops`, `favorite_trips` ont été consultées en lecture seule dans Supabase. Leur seule clé étrangère porte sur `user_id`; les identifiants transport sont des champs texte. Aucun référentiel transport n'est nécessaire pour sauvegarder ces favoris. Aucun SQL ni test d'écriture sur un compte réel n'a été exécuté.

## Administration du logo et des mouvements sociaux

Le site admin utilise les fiches `networks`, et `mouvement_social.network_id` référence cette table. La fiche IDFM est actuellement absente. La [préparation de son inscription](admin-registration.md) décrit l'ajout proposé d'une seule fiche descriptive et de son logo, soumis à autorisation ; aucune écriture n'a été effectuée. Les lignes et horaires restent fournis par Cityway.

L'app donne désormais priorité aux métadonnées administrées IDFM non vides (nom, description, région, logo), avec repli sur les valeurs locales. Les pages de mouvements sociaux enregistrent directement les logos distants, même si l'accueil n'a pas été ouvert. Elles affichent uniquement les fiches persistées, sans créer de réseau administrable virtuel.

## Vérifications reproductibles

Depuis le répertoire TUM :

```sh
python3 Tests/run_idfm_transport_tests.py
python3 Tests/run_idfm_admin_metadata_tests.py
python3 Tests/run_idfm_catalogue_presentation_tests.py
python3 Tests/run_idfm_schedule_tests.py
python3 Tests/run_idfm_stop_schedule_tests.py
python3 Tests/run_idfm_favorite_line_tests.py
python3 Tests/run_idfm_favorites_store_tests.py
python3 Tests/run_idfm_profile_favorites_tests.py
python3 Tests/run_idfm_favorite_metadata_tests.py
python3 Tests/run_idfm_direct_route_tests.py
python3 Tests/run_favorite_trip_catalog_tests.py
python3 Tests/run_favorite_trip_creation_tests.py
python3 Tests/run_favorite_trip_focus_tests.py
python3 Tests/run_favorite_trip_cityway_identity_tests.py
python3 Tests/run_cityway_overnight_tests.py
python3 Tests/run_idfm_prim_tests.py
python3 Tests/run_idfm_prim_ui_tests.py
python3 Tests/run_idfm_prim_next_passages_tests.py
python3 Tests/run_idfm_live_trip_selection_tests.py
python3 Tests/run_idfm_prim_favorites_widget_tests.py
python3 Tests/run_idfm_vehicle_progress_tests.py
python3 Tests/run_idfm_estimated_vehicle_geometry_tests.py
python3 Tests/run_idfm_estimated_marker_tests.py
```

Les suites d'horaires compilent le code de production et vérifient les mêmes réponses en fuseaux Europe/Paris et America/Los_Angeles. La compilation Xcode couvre l'app et son extension widget. Les validations PRIM comprennent 60 contrôles fournisseur, 69 contrôles d'affichage dans chaque fuseau et 46 contrôles favoris/widget dans chaque fuseau ; les 57 contrôles d'identité Cityway restent passants. Les 107 contrôles du catalogue transport et les 15 tests du proxy, ainsi que sa vérification TypeScript, passent également.
