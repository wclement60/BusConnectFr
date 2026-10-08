# URLs App Store Connect — Bus Connect

À renseigner dans **App Store Connect → App → Informations sur l’app** (ou fiche de version), une fois les fichiers déployés sur votre domaine.

## Déploiement

Hébergez le contenu du dossier `marketing/` à la racine de **busconnect.fr** (ou sous-dossier, en adaptant les URLs ci-dessous).

Exemple OVH : copier `index.html`, `support.html`, `confidentialite.html`, `mentions-legales.html` et `styles.css` dans le répertoire web public (`www/` ou équivalent).

## URLs à coller dans Apple

| Champ App Store Connect | URL recommandée |
|-------------------------|-----------------|
| **URL marketing** | `https://www.busconnect.fr/` |
| **URL d’assistance (Support)** | `https://www.busconnect.fr/support.html` |
| **URL de politique de confidentialité** | `https://www.busconnect.fr/confidentialite.html` |

## App Store (déjà dans le projet iOS)

- Fiche App Store : https://apps.apple.com/fr/app/bus-connect/id1544247813  
- Identifiant Apple : `1544247813`  
- Bundle ID : `com.bustum.app`

## Vérification avant soumission

1. Chaque URL s’ouvre en HTTPS sans erreur 404.
2. La page marketing décrit clairement l’app (fonctionnalités, lien App Store).
3. La page support explique comment contacter l’éditeur.
4. La politique de confidentialité est accessible publiquement (obligatoire si vous collectez des données).

## Fichiers locaux

| Fichier | Rôle |
|---------|------|
| `index.html` | Page marketing (URL marketing Apple) |
| `support.html` | Page d’assistance |
| `confidentialite.html` | Politique de confidentialité web |
| `mentions-legales.html` | Mentions légales |
| `styles.css` | Styles communs |
