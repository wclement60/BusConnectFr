# Favori A2 : ancien identifiant Cityway — 25 septembre 2026

## Défaut reproduit avec les réponses reçues par le simulateur

Le favori public de ligne TOHM/A2 correspond au trajet GTFS `2655`, sens `0`, de Marie Bray (`PSMMBR1`) à 16:10 vers Collège Aubrac (`PSMCOA1`) à 16:14.

La table `cityway_vj_trip_map`, lue pour le 25 septembre, associe cette course à `125793805`. Or la grille Cityway reçue pour ce jour publie ces deux passages sous `126785654`, identifiant également présent dans le favori enregistré. Les deux heures `realDateTime` sont explicitement présentes et égales aux heures théoriques. La correspondance d'arrêts de ces deux identifiants GTFS est vide.

Les réponses de la ligne Cityway `76551`, sens 1 et 2, se parsèment correctement et donnent 33 courses distinctes. Le défaut ne vient donc ni de l'absence de prévision, ni du retard égal à zéro, ni d'une ambiguïté entre les deux réponses. Le détail du favori accordait la priorité à un mapping devenu obsolète : prévisions HTTP et événements SignalR de la vraie course n'étaient plus rattachés au favori.

## Correction

La sélection d'une identité Cityway valide maintenant la présence de la course et les deux passages dans la grille du jour : bon sens, bons arrêts, bons horaires théoriques et ordre départ/arrivée. Un mapping obsolète ne supplante plus le numéro enregistré valide. Si les numéros ne sont plus utilisables, seule une course complète et unique correspondant au segment peut être retenue.

Les événements Cityway mettent directement à jour le favori, sans attendre la boucle HTTP de secours. Une prévision plus ancienne ne remplace pas une prévision déjà reçue plus récente. Le GPS conducteur ne bloque plus les prévisions de Cityway. Une suppression, ou sa levée explicitement confirmée sur les deux arrêts, est appliquée immédiatement ; les statuts manuels gardent la priorité.

Les grilles restent partagées et mises en cache par ligne/jour. Le broker Cityway reste partagé par ligne. Aucune écriture de correction dans Supabase, aucune modification des favoris des comptes, aucune notification envoyée pour cette investigation.

## Vérification

Les régressions utilisent le parseur, le sélecteur, les méthodes de rattachement et le modèle réellement compilés. Une fixture réduite aux deux passages publics de la réponse reçue le 25 septembre reproduit le défaut. Aucun identifiant de compte ni donnée d'authentification n'a été ajouté aux fixtures.

Les tests d'événements vérifient notamment : publication immédiate sans poll, bonne/ancienne course, réponse HTTP tardive, message SDH ancien, prévisions sans position, priorité manuelle, arrêt du suivi et levée explicite d'annulation.

La disponibilité du flux de l'opérateur reste distincte de la réception immédiate par l'application : les horodatages réels ne sont pas remplacés par l'heure locale pour paraître plus récents.

Validation finale : compilation complète iOS réussie. Régressions : identité et chaîne A2 réelle (41), création/cache partagé (45), branchement des prévisions (34), événements immédiats (28), service temps réel (30), fraîcheur des prévisions (19), état calendrier (25). La version compilée a été installée dans le simulateur de la capture. Le test de prévisions utilise les réponses opérateur capturées, pas une lecture visuelle des prévisions en direct après installation.
