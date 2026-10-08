# Favoris : chargement et suivi de la course

Signalement : le 25 septembre, un favori A2 Jean de la Fontaine → Collège Aubrac (15:14–15:16, lundi–vendredi) apparaît dans Tous mes favoris alors que Par jour affiche à la fois une erreur de chargement et aucun trajet prévu. Le véhicule était signalé connecté par l’utilisateur.

## Corrections

- Une annulation de tâche ou de requête lors d’un changement de vue ne devient plus une erreur de chargement. Les erreurs tardives d’un ancien compte sont ignorées. Un échec réel conserve les favoris et invalide les anciennes réponses négatives du calendrier.
- Le calendrier ne transforme plus une grille Cityway indisponible, partielle ou sans l’ancien identifiant en preuve de non-circulation. La vérification utilise le chargeur d’horaires statiques partagé avec l’ajout, avec cache et regroupement des requêtes.
- Les favoris créés depuis une carte GTFS n’enregistrent plus son hash interne comme VJourney Cityway. Les anciens champs ne sont acceptés que si la grille exacte les confirme ; le mapping du jour reste prioritaire.
- La présence d’un flux frais rattaché à la course peut confirmer sa circulation malgré une réponse négative du calendrier. Le suivi reste limité aux jours choisis, à la fenêtre autour du trajet et à l’écran actif.
- Tous mes favoris montre aussi le suivi des trajets proches du départ, avec le même rafraîchissement par réseau. Les formulaires et l’arrière-plan suspendent toujours le suivi.
- L’actualisation forcée réhydrate les détails. Les arrêts Cityway de la course exacte sont chargés même si les heures enregistrées sont déjà connues ; leurs propres séquences sont utilisées pour compter les arrêts sans les mélanger avec celles du GTFS.
- Les identifiants numériques présents dans la course GTFS restent prioritaires sur une éventuelle correspondance Cityway portant le même numéro.
- Un abonnement terminé libère sa place pour permettre une nouvelle tentative au prochain cycle. Les sessions partagées silencieuses sont réveillées par le broker existant.

## Validation

Compilation iOS Debug pour simulateur, application et extensions, sans signature : réussie.

Suites hors réseau exécutées : calendrier et annulations (25 contrôles), suivi (42), horaires Cityway/GTFS et cache (41), lecture et persistance des favoris (46), identités de la carte (41), intégration calendrier/détails/identités Cityway (27), soit 222 contrôles. Cette dernière suite extrait les fonctions applicatives réelles et vérifie aussi les collisions entre un identifiant GTFS numérique et un autre StopPoint Cityway, les horaires différents et les correspondances ambiguës. Les erreurs HTTP imprimées par la suite de persistance sont des cas d’erreur simulés.

Les chemins de code fautifs sont reproduits avec des transports contrôlés. Le véhicule de la capture à 15:12 n’a pas été observé directement : il ne s’agit pas d’une validation en temps réel sur le compte utilisateur. Aucun favori de production modifié, aucune migration et aucun service de notification déployé pour ce correctif.
