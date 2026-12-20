#!/usr/bin/env bash
# fake-iphone.sh — simula la app del iPhone: sirve H.264 Annex B por TCP igual que
# el teléfono (sin B-frames, keyframe cada 1 s, SPS/PPS antes de cada keyframe).
# Sirve para probar el receptor y v4l2loopback sin teléfono.
#
#   linux/fake-iphone.sh [puerto] [tamaño]      # p. ej. 5100 1280x720
#
# Y en otra terminal:
#   linux/iphone-cam --wifi 127.0.0.1 --port 5100
#
# Usa por defecto el puerto 5100 para no chocar con iproxy (5000) ni con el canal de control (5001).

set -uo pipefail

PORT="${1:-5100}"
SIZE="${2:-1920x1080}"

command -v ffmpeg >/dev/null 2>&1 || { echo "Falta ffmpeg: sudo apt install ffmpeg" >&2; exit 1; }

trap 'exit 0' INT TERM
echo "[fake-iphone] Sirviendo $SIZE@30 en tcp://0.0.0.0:$PORT (Ctrl+C para salir)" >&2

# ffmpeg atiende un cliente y termina cuando este se va: volver a escuchar.
while true; do
  ffmpeg -hide_banner -nostdin -loglevel error -re \
    -f lavfi -i "testsrc2=size=$SIZE:rate=30" \
    -c:v libx264 -preset ultrafast -tune zerolatency -profile:v high -pix_fmt yuv420p \
    -g 30 -bf 0 -b:v 6M -x264-params repeat-headers=1 \
    -f h264 "tcp://0.0.0.0:$PORT?listen=1"
  sleep 0.5
done
