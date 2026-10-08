# Complément Transit — 27 septembre 2026

Le service dédié `busconnect/bus-connect-idfm-api` a été déployé en production sous `dpl_DZZHQdZbQ4Ku5RHW2grndx6ovZgQ`, alias `https://bus-connect-idfm-api.vercel.app`. `TRANSIT_API_KEY` a été ajouté comme secret sensible de production à partir de la clé fournie et de l'autorisation utilisateur. Aucun secret n'est enregistré dans les sources ou le bundle. Le site principal et la BDD n'ont pas été modifiés.

## Portée

La timeline des lignes, l'estimation du véhicule et les trajets favoris IDFM utilisent `IDFMRealtimeService`. PRIM garde la priorité lorsqu'il associe la course demandée ; Transit complète les courses manquantes. Tous les modes passent par le même code officiel de ligne, sans liste de bus ou de métros sélectionnés. Les tableaux d'arrêts et le widget restent alimentés par leur service PRIM existant.

L'identité favorite reste celle de Cityway : ligne officielle, course numérique, sens, arrêt physique et ordre. Aucun ID Transit opaque n'est persisté. L'association privilégie une preuve officielle : `GetVehicleJourney` publie le code IDFM de la course Cityway, identique au `rt_trip_id` Transit. L'ID demandé, le sens, le jour de service et les références d'arrêts sont vérifiés. Les horaires théoriques peuvent ainsi différer entre versions de grilles sans changer l'identité de la course. En l'absence de ce code, l'association exige plusieurs arrêts officiels distincts et leurs heures théoriques concordantes, sans choisir le véhicule dont l'heure serait simplement la plus proche. Les doublons et associations ambiguës restent rejetés. Un code de course ne permet pas de choisir arbitrairement une occurrence sur une boucle : ses passages répétés restent vérifiés séparément. Un lot de favoris demande explicitement toutes ses courses pour qu'une course PRIM valide ne masque pas les autres courses sans prévision.

Transit ne fournit pas de date d'observation dans les réponses inspectées. Sa fraîcheur décrit donc la collecte, limitée à 60 secondes, avec `sourceRecordedAt` laissé absent. Un appel expiré ne redevient pas frais dans une nouvelle enveloppe. Les retards comparent les minutes réellement affichées. La carte conserve une seule icône avec cap pour la course sélectionnée, seulement lorsqu'une position peut être estimée depuis les prévisions associées ; aucune position GPS n'est inventée.

## Disponibilité et consommation

La clé autorise 5 appels par minute et 1 500 par mois. Le quota minute a été observé dans les headers et par une réponse 429 réelle, suivie d'un succès après le délai annoncé. Un chargement sans cache peut consommer plusieurs appels de découverte et de passages ; 1 500 appels ne correspondent donc pas à 1 500 utilisateurs. Aucune offre payante n'a été souscrite.

Caches bornés : correspondances 12 heures, prévisions 60 secondes, requêtes en vol regroupées. Les protections sont par instance Vercel, sans compteur global ni BDD. Un quota adapté auprès de Transit est nécessaire pour une diffusion publique importante. La couverture dépend aussi des prévisions publiées : lors des essais T1/T8 avaient du temps réel, T3b uniquement des horaires théoriques. Aucune garantie de couverture de chaque course ne découle du support de tous les modes.

## Validation

- Serveur : 37 tests et TypeScript passent, avec fixtures réelles bus 35, métro 2, RER E/D, Transilien H, trams T1/T8, et T3b sans temps réel.
- Swift : Transit 61 contrôles dans deux fuseaux ; PRIM 78 ; UI 111, sélection de course 30, correspondance RER 14, géométrie 102, prochains passages 35, favoris/widget 72, progression du véhicule 54 dans les deux fuseaux Paris et Los Angeles.
- Compilation Xcode app et widget réussie : `/tmp/tum-idfm-transit-official-final-build.log`.
- API de production : bus 35 HTTP 200, 58 appels de passage/10 courses/30 arrêts en 1,31 s ; métro 2 HTTP 200, 171 appels/29 courses/44 arrêts en 1,57 s ; Transilien H HTTP 200, 247 appels/34 courses/41 gares en 1,62 s ; tram T1 HTTP 200, 106 appels/21 courses/72 arrêts en 1,16 s ; RER E HTTP 200, 253 appels/32 courses/19 gares en 1,03 s. Ces valeurs sont des observations ponctuelles, pas des garanties de latence ou couverture.
- La réponse bus 35 de production a été relue par les vrais parseurs Swift et le matcher avec la grille Cityway du jour : deux courses du sens 2 associées sans ambiguïté, `126646161` et `126646162`.
- PRIM après déploiement : RER A HTTP 200, 985 appels dont 329 frais ; Bérault métro 1 HTTP 200, trois appels dont un frais. Le complément Transit ne modifie pas ce fournisseur.

Documentation fournisseur : [Transit API v4](https://api-doc.transitapp.com/v4.html). Les tests utilisent des réponses publiques réduites et n'appellent pas les fournisseurs. Les vérifications réseau sont séparées pour préserver le quota.

## Correction des écarts de grille du métro

À 17:07, la réponse du métro 2 contenait des horaires prévus décalés d’une minute par rapport à Cityway et quelques inversions de prévisions entre stations. La comparaison initiale des seuls horaires ne pouvait donc pas associer les courses. `GetVehicleJourney?VehicleJourneyId=126600349&Lang=fr` a ensuite confirmé exactement `IDFM:RATP:COU_RATP_02DIMARGUERITE1_2026_Daup02Nat201-21`, également présent dans dix appels Transit de cette réponse. Le résolveur officiel utilise cette preuve générique, sans élargir arbitrairement la tolérance temporelle. Les prévisions authentiques restent affichables à leur arrêt ; une chronologie contradictoire empêche de positionner le véhicule sur la carte.

Rejeu indépendant après cette correction : les vrais parseurs Swift conservent les 171 appels de la réponse métro 2 de production ; le code officiel associe uniquement la course Cityway `126600349`, avec ses dix prévisions, au sein de la grille complète de 220 courses. Contrôle visuel du bus 35 à 17:18 dans le simulateur : Évangile–Aubervilliers 17:19 contre 17:18 (+1), Porte d’Aubervilliers–Macdonald 17:21 contre 17:19 (+2), pied « Prévisions en temps réel ».

Les codes de course sont mis en cache pendant 24 heures avec une clé incluant ligne, course, sens et journée. Quatre recherches manquantes au maximum sont démarrées simultanément ; un lot de favoris poursuit les recherches restantes aux rafraîchissements suivants. Le résolveur refuse aussi un événement daté d’une autre journée (écart d’au moins 12 heures), tout en conservant les passages autour de minuit. Une prévision sans horaire prévu reste utilisable lorsque l’identité de sa course est établie, sans fabriquer de date théorique.

La compilation finale app/widget est réussie et installée puis lancée dans le simulateur iPhone 17 Pro Max. Le contrôle visuel supplémentaire du métro n’a pas été poursuivi pendant l’utilisation simultanée du simulateur ; son association et ses dix prévisions ont été validées avec les réponses de production et les parseurs réellement compilés.
