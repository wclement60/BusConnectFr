# Bus Connect — Promo dynamique 15 secondes

1920 × 1080 · 60 images/s · 15 secondes · musique originale stéréo.

## Contenu
- Logo authentique et palette cyan, bleu, rose.
- Interfaces animées de démonstration fondées sur les fonctionnalités de l’application.
- Plan schématique, prochains passages, Mes trajets et info trafic.
- Données fictives ; temps réel selon les réseaux et les données disponibles.

## Séquences
0–2,8125 s : Vos trajets. En plus simple.
2,8125–5,625 s : Prochains passages.
5,625–8,4375 s : Bus sur la carte.
8,4375–11,25 s : Mes trajets et info trafic.
11,25–13,125 s : Moins chercher. Mieux bouger.
13,125–15 s : Signature Bus Connect et busconnect.fr.

## Source modifiable
`busconnect.js` contient la composition, les textes et les animations.
`busconnect15/project.json` contient les pistes natives de la version visuelle.
Le script importe également le fichier audio fourni lors d’une reconstruction.
Le logo fourni provient des ressources du projet Bus Connect.

Avec Higgsedit 0.14.0, ses polices Inter et FFmpeg :

```sh
RENDER=1 higgsedit build busconnect.js
```

Musique : synthèse originale, 128 BPM, 48 kHz stéréo, environ −15 LUFS et −1,5 dBTP avant AAC.
Aucun code source de l’application n’a été modifié.
