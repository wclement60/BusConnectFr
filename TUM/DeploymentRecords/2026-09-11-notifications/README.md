# Notifications — déploiement du 11 septembre 2026

Corrections actives sur Supabase `feemilcayxlszizvedii` :

- `notify-trip-delay` version 37 ; `notify-trip-cancellation` version 49.
- `notify-bus-approaching` version 43 ; `notify-line-disruptions` version 46.
- `notify-network-banner-alert` version 44 ; `notify-ticket-update` version 19.
- Vérification JWT conservée pour les six fonctions ; toutes ACTIVE. Les 20 fichiers téléchargés après publication correspondent exactement aux sources locales.
- Migration `supabase/migrations/20260911_trip_notification_events.sql` appliquée et contrôlée. Historique conservé, unicité par événement, protection des anciennes insertions via index partiel, RPC accessible au seul service_role.

## Changements

Récupération complète des appareils par pagination, dédoublonnage des tokens, suppression de l'exclusion automatique après 60 jours, invalidation FCM plus précise et tentatives bornées. Les événements de retard/annulation distincts obtiennent un nouvel ID inbox ; les rejeux conservent ID, lecture et badge. Le seuil existant du retard reste strictement supérieur à 10 minutes.

Le test réel initial a obtenu 3 acceptations iOS sur 4 et 5 Android sur 5. Apple a renvoyé TooManyProviderTokenUpdates pour un envoi iOS ; l'utilisateur signalait son iPhone 16 Pro Max manquant. Le cache JWT APNs a ensuite été corrigé : regroupement des requêtes concurrentes, publication atomique entre fonctions, rotation glissante à 45 minutes, aucune signature non publiée envoyée. L'ancienne génération séparée des alertes réseau a été remplacée par ce cache commun.

Le second test a obtenu 4 acceptations iOS sur 4 et 5 Android sur 5, sans erreur. L'utilisateur a confirmé la réception sur son iPhone 16 Pro Max. Les tests ont ciblé uniquement son compte, sans créer de fausse perturbation publique. Une acceptation fournisseur ne garantit pas l'affichage sur chaque appareil dans toutes les conditions.

Règle de rotation vérifiée dans la [documentation Apple](https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns) : pas plus souvent que 20 minutes, renouvellement avant une heure.

## Validation et iOS

84 tests serveur réussis, 2 tests PostgreSQL/PGlite réussis (migration inchangée depuis leur exécution). Tests iOS d'identité, d'enregistrement/déconnexion et de rattrapage réussis. Nouvelle archive Release incluant le correctif de rattrapage des alertes réseau compilée et conservée dans `/Users/weibel/Library/Developer/Xcode/Archives/2026-09-11/BusConnect-notifications-banner-catchup-5.10-50.xcarchive` : version 5.10, build 50, signature Apple Development. L'archive précédente reste disponible sous `BusConnect-notifications-5.10-50.xcarchive`. Aucune soumission TestFlight/App Store effectuée ; le numéro de version/build et la distribution devront être validés lors de la publication.

L'app corrigée utilise un identifiant Keychain stable, n'envoie que le token APNs obtenu dans le processus courant et distingue les événements lors du rattrapage. Les anciennes apps continuent à fonctionner avec les correctifs serveur ; le rattrapage local corrigé nécessite la mise à jour iOS.

## Doublon d'alerte réseau signalé ensuite

L'utilisateur a reçu « KO2 perturbation girouette » une première fois, puis une seconde fois environ quatre minutes plus tard à l'arrivée d'une notification de retard. Il utilise la version App Store sur son iPhone 16 Pro Max. Les données accessibles ne suffisent pas à attribuer avec certitude ce doublon précis au rattrapage local : aucune ligne d'alerte réseau n'était encore disponible dans l'inbox consultée, et les réponses HTTP du déclencheur comprennent des expirations sans identification de la fonction. Aucun déclencheur direct reliant un retard à une alerte réseau n'a été trouvé. L'accès direct aux journaux détaillés a été refusé par le contrôle automatique parce que la méthode proposait de lire le jeton CLI dans le trousseau système ; cette méthode n'a pas été exécutée ni contournée.

Un défaut reproductible du rattrapage a été corrigé. Avant de rejouer l'inbox, iOS rapproche les notifications déjà présentes dans le centre système, y compris celles affichées sans callback de l'app. Les reçus sont aussi enregistrés avant les retours anticipés et lors d'un appui sur la notification. Une alerte réseau est reconnue par son UUID et la date de sa publication, afin qu'une véritable republication reste distincte. Les anciens payloads sont rapprochés de façon bornée dans le temps. Les tests couvrent le doublon à quatre minutes, une alerte réellement manquée, les réceptions système sans callback, les reçus anciens et les republications du même UUID.

La fonction serveur version 44 ajoute aux prochains push `notification_id` et `notification_created_at`, relus depuis l'inbox après persistance. L'envoi avance par groupes de 40 utilisateurs ; seuls les destinataires dont l'identité exacte est confirmée sont envoyés, et les échecs partiels sont signalés. Cette identité complète permet le rapprochement précis dans la prochaine app. Elle est compatible avec les anciennes apps, sans pouvoir leur ajouter la nouvelle logique iOS. Les trois fichiers de la fonction ont été téléchargés après déploiement et comparés octet pour octet aux sources testées ; état ACTIVE et vérification JWT conservée. Aucun faux test d'alerte publique n'a été envoyé pour cette correction.

## Sauvegardes et retour arrière

Les sources de production précédentes sont conservées dans `production-before/`. La copie locale d'alerte réseau antérieure à la fusion de production est conservée dans `local-before-banner-merge/`.
La version 43 de l'alerte réseau, précédant uniquement l'ajout d'identité de publication, est conservée dans `banner-before-identity/index.ts`. Les empreintes de la version 44 vérifiée sont dans `banner-identity-deployed-source-sha256.json`.

Après la migration, ne pas redéployer directement les anciennes fonctions retard/annulation : leur ancien conflit `(user_id,trip_id)` n'est plus applicable globalement. Tout retour arrière doit conserver l'appel RPC ou adapter explicitement la persistance. Ne pas restaurer la contrainte globale sans traiter les événements distincts désormais légitimes.

Une notification ancienne rejouée exactement à la transition peut créer une nouvelle entrée : les anciennes lignes ne possèdent pas l'identité de leur événement source. L'actualisation iOS peut aussi rattraper une ancienne notification récente auparavant connue uniquement par sa course. Aucun nettoyage destructif des anciennes notifications ou des enregistrements d'appareils n'a été exécuté.
