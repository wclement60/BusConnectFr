# Jeux concours iOS

L’application TUM utilise les concours et les comptes Supabase existants de Bus Connect. La configuration, les participants et la modération restent dans l’administration du site `/admin/concours`.

## Fonctionnement

- Accueil : bandeau sans affiche, également présent dans la liste des lignes du réseau par défaut. L’affiche apparaît uniquement dans le détail.
- Menu : entrée « Jeux concours » dès qu’au moins une édition est visible, archives comprises.
- Les modes OFF / Prochainement / ON et les dates proviennent du serveur. Actualisation au premier plan toutes les 30 secondes, avec transitions locales aux heures de début et de fin. Une erreur de chargement masque la promotion périmée.
- La connexion et l’inscription réutilisent `AuthStore` et `AuthView`. Le serveur refuse toute participation sans compte authentifié non anonyme.
- La visibilité utilise `get_visible_contests()` : un compte connecté envoie sa session partagée, y compris s’il est administrateur. Les éditions OFF et les exclusions de ce compte restent absentes du menu, du bandeau et des fiches ouvertes par lien direct. Seul un visiteur réellement déconnecté utilise la clé anonyme ; une session expirée, invalide ou en cours de changement ne déclenche jamais un repli anonyme.
- La connexion, la déconnexion et le changement de compte retirent immédiatement le catalogue et le bandeau précédents, annulent les requêtes en cours et chargent le contexte actuel. Les réponses anciennes sont ignorées, même après un aller-retour entre deux comptes. Le lien d’invitation reste conservé pour reprendre le parcours, mais ne rend pas visible un concours exclu.
- Le lien préremplit le code et le conserve pendant la connexion. L’utilisateur accepte le règlement, atteste l’âge requis et appuie sur « Je participe ». Ouvrir un lien seul ne crée aucune participation.
- Les chances et les parrainages sont calculés par les RPC existantes : 1 chance à l’inscription et 1 chance par ami participant avec le code pour l’édition actuelle. Chaque nouveau concours conserve ses propres inscriptions et son historique.
- Une invitation reçue pendant une autre fenêtre reste en attente. Une nouvelle invitation ne peut pas être effacée par la fermeture de la précédente.

## Sources

- `TUM/Core/Contests` : modèles, service, état partagé et invitations persistées.
- `TUM/Features/Contests` : catalogue, participation et bandeau.
- `TUM/Core/Supabase/SupabaseService.swift` : extension réutilisant la session existante, exclue de la cible widget.
- `TUM/App/TUMApp.swift` : liens personnalisés et Universal Links.

## Prérequis des exclusions par compte

La migration serveur fournissant `get_visible_contests()` doit être installée avant de distribuer cette version de l’application. La RPC est accessible aux visiteurs et aux comptes connectés, renvoie les mêmes champs `Contest` et applique les exclusions avec `auth.uid()`, sans privilège de visibilité admin. `enter_contest` et `get_contest_entry` vérifient également cette exclusion côté serveur. Si la nouvelle RPC n’est pas encore disponible, l’application masque les concours avec un état indisponible plutôt que de contourner le filtre via l’ancienne table publique.

## Vérifications

Depuis la racine du projet :

```sh
bash scripts/contests/run.sh
xcodebuild -workspace TUM.xcworkspace -scheme TUM -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/tum-contests-build CODE_SIGNING_ALLOWED=NO build
```

Le 10 septembre 2026 : 86 assertions passent (modèles, liens, auth/RPC simulées, changements de session, transitions de dates et persistance). La compilation de l’application et des extensions réussit. Sur iPhone simulé iOS 26.5 : ouverture à froid, seconde invitation à chaud, code conservé au retour de la connexion, bandeau sans image et accès depuis le menu vérifiés. Aucun compte ni participant réel créé par ces tests.

Le 11 septembre 2026 : **132 assertions simulées** passent après l’ajout de la visibilité par compte. Elles couvrent le catalogue invité/connecté/exclu, l’absence de repli anonyme sur erreur, le renouvellement de session, les réponses arrivant après connexion/déconnexion/changement de compte, le menu et le bandeau masqués immédiatement, les invitations directes et les transitions de dates. Les tests utilisent uniquement des réponses locales simulées et ne créent aucun compte ni participant réel.

La compilation Debug pour le simulateur réussit également le 11 septembre 2026, application et extensions incluses, sans signature ni installation. Le processus termine avec le code 0 ; le journal ne contient aucune erreur de compilation, de lien ou d’espace disque. Aucun changement de version ni de configuration de distribution n’est effectué.

## Distribution et liens HTTPS

Les entitlements déclarent `applinks:www.busconnect.fr` et `applinks:busconnect.fr`. Le site prépare l’association pour l’identifiant signé vérifié `R9K8HSB749.com.bustum.app`.

La capacité **Associated Domains** a été activée le 10 septembre 2026 dans le portail Apple pour l’App ID `com.bustum.app`, équipe `R9K8HSB749`. L’enregistrement a été confirmé après réouverture de la fiche : capacité cochée et bouton Save désactivé.

Le profil de **développement** a été régénéré par Xcode avec `-allowProvisioningUpdates` le 10 septembre 2026 à 17:41:15 UTC. Le profil intégré au nouveau build a été décodé : identifiant `R9K8HSB749.com.bustum.app`, entitlement `com.apple.developer.associated-domains` autorisé avec la valeur `*`. Le profil compatible est confirmé ; la signature du build sur appareil reste à vérifier et aucune signature de distribution n’est encore confirmée.

Avant publication : créer une archive de distribution, vérifier son profil et les domaines de l’application signée, déployer le site (pages concours et fichier AASA), puis distribuer la nouvelle application. La compilation de contrôle documentée ci-dessus utilise le simulateur sans signature. L’archive de distribution et la publication App Store restent à effectuer.

Vérifier ensuite les liens HTTPS sur appareil depuis Messages ou Mail. Si l’app n’est pas installée, la page web permet de rejoindre la boutique ; après installation, rouvrir le lien pour récupérer le code. Le passage par l’App Store ne garantit pas une reprise automatique de l’invitation.
