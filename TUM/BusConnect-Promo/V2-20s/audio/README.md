# Bus Connect — bande son 20 secondes

Fichier à monter : `busconnect-audio-20s.wav` (20 s, stéréo, PCM 48 kHz / 16 bits).
Copie AAC : `busconnect-audio-20s.m4a`.

Voix de synthèse féminine française : Microsoft Edge `fr-FR-DeniseNeural`.
Musique originale créée par synthèse, sans samples ni musique extraite de la référence.

`audio-manifest.json` contient le script, les placements précis et les mesures LUFS / dBTP.
`voiceover-20s.wav` contient la voix seule avec son placement temporel.
`music-ducked-20s.wav` contient la musique atténuée pendant les phrases.
`voiceover.srt` fournit les sous-titres par phrase.

Reproduction : installer `edge-tts==7.2.8` et `numpy`, disposer de `ffmpeg`, puis exécuter `generate_voice.py`, `generate_music.py`, `build_audio.py`. Le premier script requiert un accès Internet et transmet uniquement les phrases du spot au service de synthèse vocale.

Master WAV mesuré : -15.22 LUFS intégrés, -1.50 dBTP. Le niveau vocal est prioritaire et la musique est atténuée durant les phrases.
