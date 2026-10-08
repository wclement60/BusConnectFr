# IDFM — arrêts non desservis et info trafic

8 octobre 2026. Serveur publié et vérifié, code iOS compilé.

## Production

Projet existant `busconnect/bus-connect-idfm-api`, déploiement
`dpl_DPfSxNGdawirJLFgi59pLMoh4bFk` (READY), alias
https://bus-connect-idfm-api.vercel.app.

- `/api/idfm/gtfs` : champ additif `skippedStops`, provenant de SKIPPED explicite, avec course, jour de service, ligne, arrêt et séquence. Les anciens clients restent compatibles.
- `/api/idfm/alerts` : alertes du pont public Jouca (données IDFM), cache partagé 120 s, CDN confirmé HIT. Aucune clé fournisseur envoyée au client. Les horaires statiques restent sur le VPS.
- Sonde publique : N12 264 passages / 19 visites non desservies lors du relevé ; 956 alertes globales. Voir `public-verification.json` pour date et contexte exacts.
- CANCELED du producteur reste filtré : certaines annulations y sont inférées depuis l'absence de données. Une prévision absente ne signifie jamais une suppression.

## iOS

- Statuts SKIPPED strictement associés au GTFS publié dans timeline, positions et horaires à l'arrêt. Visites répétées distinctes, séquence zéro acceptée, statut seul sans horaire accepté, données expirées retirées. Les suppressions administrateur gardent la priorité.
- Même bandeau rouge et écran détail qu'auparavant ; badge de perturbation dans la liste des lignes. Identifiants GTFS exacts pour éviter les homonymes.
- Le fournisseur peut associer une alerte aux lignes partageant les mêmes arrêts. Un titre visant explicitement un seul bus restreint les IDs déjà fournis ; il ne crée jamais d'association. Fixture réelle : trois alertes N12 conservées, Bus 71 exclue.
- Périodes distinctes, échéances, bornes ouvertes et contenu textuel HTML converti en texte. Une alerte générale de ligne ne supprime pas automatiquement ses arrêts.

## Vérifications

- TypeScript et 84 tests proxy : PASS.
- Fournisseur/présentation trafic iOS : 70 checks dans Europe/Paris et America/Los_Angeles.
- SKIPPED : parser 120, adaptation 94, positions 35, horaires à l'arrêt 69, tri 41, tous dans deux fuseaux ; parcours IDFM historique également validé.
- UI timelines : 48 × 2 ; écran/source 54 × 2 ; manuel 46 ; catalogue 60.
- Build complet iOS final : BUILD SUCCEEDED (`ios-build-final.log`).
- Contrôle visuel simulateur : badge ! dans les lignes, bandeau rouge N12, footer En ligne et carte/horaires en direct. Ce contrôle a révélé l'alerte Bus 71 ; le filtre a ensuite été corrigé et vérifié sur fixture publique réelle, puis recompilé.
- La navigation automatique a été arrêtée quand l'utilisateur a repris le simulateur sur RER B. La version finale après correction du filtre et des périodes ouvertes doit être relancée depuis Xcode. Aucune publication App Store effectuée.
