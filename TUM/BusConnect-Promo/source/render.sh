#!/bin/zsh
set -euo pipefail
PROMO_SOURCE_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
PROMO_APP_DIR="$(cd -- "$PROMO_SOURCE_DIR/../.." && pwd)"
PROMO_TEMP_DIR="$(mktemp -d /tmp/bus-connect-render.XXXXXX)"
trap 'rm -rf -- "$PROMO_TEMP_DIR"' EXIT
cd -- "$PROMO_APP_DIR"
swiftc -O -module-cache-path "$PROMO_TEMP_DIR/cache" "$PROMO_SOURCE_DIR/render.swift" -o "$PROMO_TEMP_DIR/render"
"$PROMO_TEMP_DIR/render" --stills
"$PROMO_TEMP_DIR/render" | ffmpeg -hide_banner -loglevel warning \
  -f rawvideo -pixel_format bgra -video_size 1920x1080 -framerate 60 -i pipe:0 \
  -i "$PROMO_SOURCE_DIR/music-original.wav" \
  -c:v libx264 -preset fast -crf 18 -pix_fmt yuv420p \
  -c:a aac -b:a 192k -ar 48000 -t 30 -movflags +faststart \
  -y "$PROMO_SOURCE_DIR/../Bus-Connect-presentation-V1.mp4"
ffmpeg -hide_banner -loglevel error -framerate 1 -i "$PROMO_SOURCE_DIR/frame-%d.png" \
  -vf 'scale=640:360,tile=3x3' -frames:v 1 -y "$PROMO_SOURCE_DIR/../apercu.jpg"
