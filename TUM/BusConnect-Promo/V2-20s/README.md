# Bus Connect — Promo 20 secondes

Livrable : `Bus-Connect-promo-20s.mp4` — 20,000 s, horizontal 1920 × 1080, 30 images/s, H.264 et AAC stéréo 48 kHz. Sous-titres séparés : `Bus-Connect-promo-20s.srt`.

Direction visuelle inspirée de la référence fournie : fond clair, grille discrète, typographie animée, cartes flottantes, zooms courts et transitions rapides. Logo authentique et palette cyan/rose Bus Connect. Composition, interfaces, carte schématique et musique originales.

## Déroulé

- 0–3,4 s : logo, téléphone animé et promesse « Le quotidien. En plus simple. »
- 3,4–6,7 s : prochains passages et horaires.
- 6,7–10,4 s : ligne et bus sur la carte.
- 10,4–15,3 s : arrêts favoris et info trafic.
- 15,3–20 s : logo, « Moins chercher. Mieux bouger. », invitation à découvrir l’app et busconnect.fr.

## Voix et son

Voix française féminine synthétique : `fr-FR-DeniseNeural`. La narration est découpée et synchronisée avec les scènes. Musique originale produite par synthèse, sans sample externe. Le niveau de la musique baisse pendant la parole. Master WAV : environ −15,22 LUFS intégrés, crête vraie −1,50 dBTP avant conversion AAC.

Texte : « Avec Bus Connect, vos trajets deviennent plus simples. Consultez les prochains passages. Repérez votre bus sur la carte. Retrouvez vos arrêts favoris et les infos trafic. Bus Connect. Moins chercher. Mieux bouger. »

## Sources et reproduction

- `source/render.swift` : dessin et animation AppKit/CoreGraphics.
- `source/render.sh` : export visuel et assemblage final sur macOS (Swift et FFmpeg).
- `source/frame-0.png` à `source/frame-5.png` : images de contrôle.
- `audio/generate_voice.py` et `audio/voice-script.json` : génération et texte de la voix.
- `audio/generate_music.py` : musique synthétisée.
- `audio/build_audio.py` : synchronisation, mixage et normalisation.
- `audio/audio-manifest.json` : timings exacts et mesures audio.
- `audio/busconnect-audio-20s.wav` : master prêt à assembler.

Le logo est lu depuis `Assets.xcassets/busconnect-logo.imageset/busconnect-logo.png` dans le projet parent. La V1 reste conservée à son emplacement initial.

## Vérification et portée

Les six images clés ont été inspectées visuellement, avec une seconde revue indépendante. Le MP4 final a été entièrement décodé avec FFmpeg ; FFprobe confirme une durée de 20,000 secondes pour la vidéo et l’audio. Contrôle technique de l’audio effectué ; aucune validation par écoute humaine n’est revendiquée.

Les interfaces sont des reconstitutions animées avec des données de démonstration, et non des captures de l’app. Le temps réel dépend des réseaux et des données disponibles, comme indiqué dans les scènes concernées. Les fonctionnalités ont été vérifiées dans les sources de l’application. Aucun code de l’application n’a été modifié.
