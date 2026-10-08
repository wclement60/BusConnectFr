# Correction du renouvellement de session — 27 septembre 2026

Le client Supabase REST partage ses jetons entre l'app et le widget. Son ancien verrou reposait sur deux écritures UserDefaults non atomiques ; après 1,2 seconde d'attente, un second processus pouvait continuer alors que le premier renouvellement était toujours en cours. Il pouvait ainsi réutiliser un refresh token déjà consommé et recevoir `HTTP 400 / refresh_token_already_used`. Les chargements du profil et des préférences renouvelaient aussi systématiquement une session encore valide.

## Correction

- Un verrou système `flock` dans l'App Group sérialise les renouvellements entre processus. Les appels concurrents du même processus partagent une seule tâche. Un délai d'attente dépassé n'autorise jamais une seconde rotation ; le noyau libère le verrou si son processus meurt.
- Les jetons partagés sont relus après acquisition du verrou. Les connexions, récupérations de compte et déconnexions utilisent le même verrou, sans bloquer le MainActor ni le reprendre récursivement.
- Une génération locale et la vérification du jeton courant empêchent une réponse ancienne d'écraser une connexion récente ou de ressusciter une session déconnectée. Un 401 tardif réutilise le JWT déjà renouvelé.
- Un refus définitif, dont `refresh_token_already_used`, arrête les tentatives avec ce jeton et invalide uniquement la session encore concernée. Les erreurs réseau, HTTP 429 et HTTP 5xx conservent la session.
- La déconnexion efface immédiatement les données locales. Si le verrou est indisponible ou l'attente annulée, un marqueur local empêche l'adoption du miroir partagé, y compris au redémarrage. Le stockage partagé n'est jamais modifié en contournant un verrou occupé ; une connexion explicite retire le marqueur.

La correction évite les nouvelles courses de rotation. **Un refresh token déjà consommé ou révoqué ne peut pas être réparé côté client : une reconnexion peut être nécessaire.**

## Validation

```sh
python3 Tests/run_auth_refresh_concurrency_tests.py
python3 Tests/run_supabase_error_regression_tests.py
```

- 33 assertions sur le code de production : regroupement de 30 appels, expiration, 401 tardif, refus définitif, réseau indisponible, 429/503, connexion/déconnexion en cours, verrou indisponible et annulation.
- Quatre scénarios avec de vrais processus séparés : une seule rotation pour une réponse factice de deux secondes, connexion concurrente, déconnexion concurrente, libération du verrou après arrêt du détenteur.
- 45 assertions sur les erreurs Supabase et leur classification.

Les tests utilisent uniquement des jetons synthétiques, un endpoint simulé et un stockage temporaire isolé. Aucune session réelle, clé ou donnée utilisateur n'a été manipulée ; aucune requête réseau ni écriture en BDD n'a été nécessaire.

La compilation finale Xcode de l’app et du widget a réussi. La version corrigée a été installée et lancée dans le simulateur iPhone 17 Pro Max.
