# MOMENTUM — 15-second motion design showreel

1920 × 1080 · 60 fps · 15.000 seconds · original stereo soundtrack at 128 BPM.

## Contents
- `momentum.js`: portable native composition authoring source, including audio.
- `sculpture.glsl`: editable procedural chrome sculpture.
- `momentum/project.json`: native composition with editable text, vector layers and keyframes. The saved preview project contains the visuals; rebuilding the source also imports the supplied soundtrack.
- `audio/showreel.wav`: original 48 kHz stereo score.
- `audio/build_soundtrack.py`: reproducible music and sound synthesis.

## Rebuild
Requires a matching Higgsedit native runtime (built with 0.14.0), built-in Inter and JetBrains Mono fonts, native shader support and ffmpeg.

Run from this folder:

```sh
RENDER=1 higgsedit build momentum.js
```

The export is written inside `momentum/renders/`. All six scenes use editable native composition layers; the sculpture is a native procedural pixel shader.

## Timeline
00.000–02.8125 Make it move
02.8125–05.625 Form in flux
05.625–08.4375 Type in motion
08.4375–11.250 Control the chaos
11.250–13.125 Every frame counts
13.125–15.000 Momentum signature
