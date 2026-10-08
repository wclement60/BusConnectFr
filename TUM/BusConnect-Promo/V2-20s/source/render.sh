#!/bin/zsh
set -euo pipefail
PROMO_SOURCE_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
PROMO_OUTPUT_DIR="$(cd -- "$PROMO_SOURCE_DIR/.." && pwd)"
PROMO_TEMP_DIR="$(mktemp -d /tmp/bus-connect-v2.XXXXXX)"
trap 'rm -rf -- "$PROMO_TEMP_DIR"' EXIT
swiftc -O -module-cache-path "$PROMO_TEMP_DIR/cache" "$PROMO_SOURCE_DIR/render.swift" -o "$PROMO_TEMP_DIR/render"
"$PROMO_TEMP_DIR/render" --stills
"$PROMO_TEMP_DIR/render" | ffmpeg -hide_banner -loglevel warning \
  -f rawvideo -pixel_format bgra -video_size 1920x1080 -framerate 30 -i pipe:0 \
  -an -c:v libx264 -preset fast -crf 17 -pix_fmt yuv420p \
  -color_primaries bt709 -color_trc bt709 -colorspace bt709 -t 20 \
  -movflags +faststart -y "$PROMO_SOURCE_DIR/picture.mp4"
ffmpeg -hide_banner -loglevel error -framerate 1 -i "$PROMO_SOURCE_DIR/frame-%d.png" \
  -vf 'scale=640:360,tile=3x2' -frames:v 1 -y "$PROMO_OUTPUT_DIR/apercu.jpg"
ffmpeg -hide_banner -loglevel error -i "$PROMO_SOURCE_DIR/picture.mp4" \
  -i "$PROMO_OUTPUT_DIR/audio/busconnect-audio-20s.wav" \
  -map 0:v:0 -map 1:a:0 -c:v copy -c:a aac -b:a 256k -ar 48000 -t 20 \
  -metadata title='Bus Connect — Vos trajets, simplement' \
  -movflags +faststart -y "$PROMO_OUTPUT_DIR/Bus-Connect-promo-20s.mp4"
