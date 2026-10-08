# Horaires du site et GTFS du VPS

État au 7 octobre 2026 : backend publié sur `https://gtfs.busconnect.fr`, release `20261007-website-vps`. Site publié sur https://www.busconnect.fr, déploiement Vercel `dpl_55kyrX7ZoiWZWpdVpbGXEmmJGH94`. Les pages STAR/TBM, le plan et un calcul STAR ont été vérifiés après publication.

Le site utilise les GTFS publiés pour les pages réseau, ville et ligne, les horaires et timelines, les tracés du plan interactif, la recherche d’itinéraires, les suggestions Néo et les libellés des favoris. Les fournisseurs externes de temps réel, de marche et de trajets restent complémentaires.

## Choix automatique du fournisseur

Le registre public `/v1/networks` décide du fournisseur, sans liste de réseaux codée dans chaque écran :

- Un réseau publié et activé est lu sur le VPS, avec son `network_id` exact.
- Un réseau absent des `managedNetworkIds` du registre reste sur les anciennes données SQL.
- Un réseau géré mais désactivé ou indisponible ne reprend pas silencieusement ses anciens horaires SQL. Une panne du registre ne vaut pas autorisation de repli.

Les anciens identifiants SQL contenant des espaces, comme `TRIO 3`, restent compatibles. Les identifiants des réseaux du VPS conservent leur validation stricte. Aucune mise en minuscules automatique n’est effectuée.

## Données et consommation

Les lectures statiques faites dans le navigateur vont directement au VPS, sans jeton d’administration ni proxy Vercel. Les pages rendues côté serveur, les API de calcul d’itinéraires et certaines lectures temps réel restent exécutées par le site : leur activité peut donc consommer des ressources Vercel. Les téléchargements et calculs du VPS consomment aussi son trafic, sa mémoire et son processeur.

Supabase conserve les comptes et les favoris, les actions manuelles datées, les villes des arrêts et les réglages de présentation des lignes. Les identifiants enregistrés dans les favoris ne sont pas réécrits. Une correction manuelle d’horaire s’applique par réseau, course et date de service ; elle reste distincte du GTFS importé et des prédictions temps réel.

## Cohérence et caches

Une recherche ou une timeline épingle la version de son snapshot, y compris pour ses arrêts et tracés. Une nouvelle publication peut ainsi remplacer le catalogue sans mélanger deux versions dans la même lecture. Les anciennes versions restent utilisables pendant leur rétention sur le VPS.

Les requêtes simultanées identiques sont regroupées. Le transport public garde le registre pendant 30 secondes et les lectures épinglées pendant 5 minutes, dans un cache mémoire borné. Les modifications manuelles ont un cache séparé de 30 secondes ; les villes et réglages visuels, de 60 secondes. Les catalogues des pages ville/ligne sont revalidés toutes les 5 minutes. Ces durées concernent les caches applicatifs, pas la fréquence d’import du réseau.

## Passer un autre réseau au VPS

1. Ouvrir `/admin/gtfs-auto-update` et choisir **Configurer un réseau existant**.
2. Conserver son `network_id` exact, notamment la casse : `tbm` et `TBM` sont deux identifiants distincts. Renseigner l’URL GTFS et, si nécessaire, les agences à importer.
3. Lancer l’import, vérifier sa réussite et la couverture des dates, puis activer le réseau publié.
4. Enregistrer la fréquence des vérifications automatiques. Une vérification ne produit une nouvelle publication que lorsqu’un changement le nécessite.
5. Vérifier une ligne, un arrêt, un itinéraire et les favoris du réseau sur le site.

Une fois la publication activée, le registre permet aux différents lecteurs du site de sélectionner le VPS automatiquement. Pour rectifier un identifiant saisi par erreur, utiliser **Corriger l’identifiant** dans l’administration, conformément à [l’administration des sources GTFS](gtfs-service-admin.md).

## Flux de véhicules sans date de service

Pour un flux GTFS-RT qui omet la date, comme STAR, la timeline peut retrouver une date unique à partir de l’horodatage fournisseur, du calendrier actif et de la plage horaire de la course exacte. La recherche est bornée et respecte les horaires après minuit et les changements d’heure ; une ambiguïté ne produit pas d’heure inventée. Les modifications manuelles utilisent la date ainsi vérifiée. Cette résolution ne crée pas une prédiction temps réel ou une position dans la course absente du fournisseur.
