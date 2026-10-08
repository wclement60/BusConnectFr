# Bus Connect — première maquette animée

Vidéo horizontale de 30 secondes, 1920 × 1080, 60 images/s, MP4 H.264 et audio AAC stéréo.

Le style reprend le principe de la référence fournie : fond blanc, typographie animée, mots en capsules, éléments d’interface, zooms et transitions courts. La composition, les textes, la carte et la musique sont originaux. Le logo vient des ressources du projet Bus Connect.

Les interfaces sont reconstituées pour cette maquette et utilisent des données de démonstration. La carte est schématique. Il ne s’agit pas de captures de l’application. Le suivi en temps réel dépend des données disponibles pour chaque réseau. Aucune fonction de calcul d’itinéraire n’est annoncée.

## Livrables

- `Bus-Connect-presentation-V1.mp4` : vidéo avec musique.
- `apercu.jpg` : aperçu des neuf séquences.
- `source/render.swift` : animation modifiable, dessinée avec AppKit/CoreGraphics.
- `source/music-original.wav` : musique originale de 30 secondes, 120 BPM.
- `source/generate_music.py` : générateur musical (Python et NumPy).
- `source/render.sh` : nouvelle exportation sur macOS avec Swift et FFmpeg.

## Séquences

0–3 s : « Vos trajets, simplement. »

3–5 s : introduction des horaires.

5–10,5 s : carte des prochains passages.

10,5–12,5 s : introduction du plan.

12,5–18 s : tracé de la ligne et déplacement du bus.

18–20 s : introduction des favoris.

20–25 s : arrêts favoris et info trafic.

25–27 s : « Moins chercher. Mieux bouger. »

27–30 s : logo et signature.

## Vérifications

Les images des neuf séquences ont été inspectées. Le fichier vidéo a été contrôlé avec FFprobe et décodé avec FFmpeg. Musique : environ −16,1 LUFS intégrés, true peak −1,8 dBTP avant conversion AAC.

Aucun code source de l’application n’a été modifié.
