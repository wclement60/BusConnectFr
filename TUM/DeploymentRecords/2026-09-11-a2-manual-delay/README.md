# A2 TOHM — retards manuels du 11 septembre 2026

## Incident confirmé en production

Le déclencheur `notify-trip-delay` est actif. Les insertions dans `delayed_trips`
ont appelé la fonction, qui a répondu HTTP 200 `Route not found` avant toute
création de notification. Aucune entrée inbox n'existait pour ces deux courses.

- `125793054` : 14 min, création 14:32:13 UTC ; réponse pg_net `363431`
  à 14:32:13.908752 UTC, `Route not found`.
- `125793055` : 20 min, création 14:41:02 UTC ; réponse pg_net `363486`
  à 14:41:04.334452 UTC, `Route not found`.

L'utilisateur avait saisi 15 et 20 minutes. La première valeur encore présente
lors du diagnostic était 14 minutes ; les deux valeurs dépassent le seuil
existant, strictement supérieur à 10 minutes.

Les identifiants enregistrés sont des courses Cityway actuelles, absentes de
`trips`. La table de correspondance `cityway_vj_trip_map`, alimentée le 1er
septembre pour cette date, contenait les anciens identifiants `124194xxx`.
La fonction cherchait uniquement une égalité directe dans `trips`.

Les horaires publics Cityway et les horaires GTFS ont confirmé :

- `125793054` : A2, Collège Aubrac 16:17 → Gare 16:40 ; GTFS `2656`.
- `125793055` : A2, Gare 16:48 → Collège Aubrac 17:14 ; GTFS `2657`.

## Correction serveur déployée

`notify-trip-delay` version 38 est ACTIVE sur `feemilcayxlszizvedii`, avec
vérification JWT conservée. Les cinq fichiers téléchargés après déploiement sont
identiques aux sources testées ; empreintes dans `deployed-source-sha256.json`.

La résolution cherche d'abord la course GTFS, puis une correspondance Cityway
exacte pour le réseau et la date. Si elle manque, les horaires Cityway actuels
retrouvent la course par son `vehicleJourneyId` exact et une ligne du même réseau
associée sans ambiguïté aux favoris. La notification conserve l'identifiant source.
Les erreurs de recherche sont signalées explicitement. Le seuil, les préférences,
la persistance inbox et la distribution APNs/FCM conservent leur fonctionnement.

La recherche externe est limitée à quatre requêtes concurrentes, huit secondes
par requête et vingt secondes au total. Le déclencheur avait un délai de cinq
secondes : `20260911_trip_delay_webhook_timeout.sql` l'a porté à soixante secondes.
Le contrôle transactionnel et l'empreinte de la définition hors délai confirment
que la configuration et l'état actif ont été conservés exactement.

Validation : 96 tests serveur réussis, dont les deux courses réelles avec 15 et
20 minutes, les identifiants périmés, les réseaux et dates distincts, les noms de
ligne ambigus, le lendemain matin, une arrivée après minuit et les erreurs de
lecture. APNs/FCM sont simulés dans les tests. Le résolveur téléchargé de production
a également retrouvé les deux courses avec les données publiques en lecture
seule, en environ une seconde chacune lors de la dernière vérification.

Les deux notifications initialement manquées n'ont pas été rejouées. Aucun test
push public ni changement des retards existants n'a été effectué. Aucun contrôle
de réception effective sur le téléphone de l'utilisateur n'a donc été réalisé.

## Correctif iOS

L'administration de la carte réutilise la résolution de course des favoris :
identifiant GTFS connu, correspondance Cityway exacte, puis recherche par ligne,
arrêt, heure théorique, direction GTFS et date. Les réponses devenues obsolètes
après un changement de course ou de date sont ignorées.

Validation : 13 contrôles de régression de l'identité admin, 46 assertions du
statut manuel et compilation complète iOS Simulator réussis. Cette modification
locale nécessite une prochaine distribution de l'app pour atteindre les appareils.

## Sauvegarde

La fonction de production avant modification est sauvegardée dans
`production-before/`. Ses quatre fichiers étaient identiques aux sources locales
avant ce correctif. Aucune donnée métier ni notification historique n'a été
modifiée pendant le diagnostic.

Le retour à la fonction sauvegardée ne nécessite pas de modifier les données :
le délai de soixante secondes reste compatible avec cette version antérieure.
