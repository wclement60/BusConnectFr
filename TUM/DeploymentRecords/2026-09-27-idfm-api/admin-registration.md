# Fiche IDFM pour l'administration du site

Préparation seulement : aucune écriture en BDD ou dans Storage n'a été exécutée.

## Constat vérifié le 27 septembre 2026

- La lecture de `networks` avec l'identifiant IDFM ne retourne aucune fiche.
- Le site `/Volumes/KINGSTON/Bus Connect FR` utilise `networks` pour l'administration des logos et la liste des réseaux des mouvements sociaux. Il n'exige pas de lignes ou d'horaires GTFS pour les afficher.
- La définition PostgREST confirme que seuls `network_id` et `network_name` sont obligatoires dans `networks`, et que `mouvement_social.network_id` référence cette table. Une entrée uniquement virtuelle dans le sélecteur ne suffirait donc pas.
- Le téléchargement du logo dans l'admin exige également une fiche réseau existante. Il écrit le fichier dans le bucket `network-logos`, puis son URL publique dans `networks.logo_url`.

## Opérations proposées, soumises à l'accord du propriétaire

1. Insérer uniquement la fiche descriptive `public.networks` du fichier `admin-network-registration.json`, avec la clé exacte `IDFM`. Relire auparavant les identifiants équivalents sans tenir compte de la casse. Si IDFM existe entre-temps, relire sa fiche et ne pas écraser les choix administrateur. Si une clé différente telle que `idfm` existe, arrêter l'inscription pour examiner ses références avant toute écriture.
2. Téléverser `Logos/networks/idfm.png` dans `network-logos/idfm.png`, puis renseigner son URL publique versionnée dans `networks.logo_url`, selon la convention de l'admin existant. Le PNG provient du SVG exact demandé et fonctionne dans le site, l'app et le widget.
3. Vérifier la présence d'IDFM dans la liste admin réseaux et dans les réseaux sélectionnables des mouvements sociaux.

Ne créer ni `agency`, ni import GTFS, ni tâche d'actualisation, ni ligne, arrêt, course ou horaire. Ne pas renseigner `network_code` avec 47 : 47 identifie l'opérateur dans l'API et n'est pas un code réseau de temps réel. Ne pas publier de statut ou message de mouvement social : l'administrateur choisira les informations de chaque événement.

L'API habituelle `POST /api/admin/networks` crée aussi une ligne `agency`. Pour respecter ce périmètre d'une seule fiche, l'opération préparée utilise seulement `networks` ; les listes et l'upload de logo existants acceptent un réseau sans agence.

## Compatibilité de l'app préparée

Le catalogue API reste responsable des lignes et des horaires. Les métadonnées administrées non vides (nom, description, région, logo) ont priorité sur la présentation locale IDFM. Le catalogue local et son logo restent des replis. Les listes d'administration des mouvements sociaux n'inventent pas de fiche absente de `networks`.
