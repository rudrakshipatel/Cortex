#!/usr/bin/env bash
# Prepare the iPhone voice-mode screen recording for the reel.
#   bash tools/prep-voice.sh <recording.mp4|.mov> [start_seconds] [duration_seconds]
# Writes public/app/voice.mp4 (30 fps, 1206x2622, silent) and
# public/audio/voice.wav (the conversation audio, 48 kHz, levelled).
# Then: set VOICE.hasFootage = true in src/CortexIntro.tsx, set
# "voiceDuck": [17, 22] in src/timeline.json, and run npm run music && npm run render && npm run finish.
set -euo pipefail
cd "$(dirname "$0")/.."
IN="$1"; SS="${2:-0}"; DUR="${3:-8}"
ffmpeg -v error -y -ss "$SS" -t "$DUR" -i "$IN" -an \
  -vf "fps=30,scale=1206:2622:force_original_aspect_ratio=increase,crop=1206:2622,format=yuv420p" \
  -c:v libx264 -crf 15 -g 10 public/app/voice.mp4
ffmpeg -v error -y -ss "$SS" -t "$DUR" -i "$IN" -vn -ac 2 -ar 48000 \
  -af "highpass=f=90,afftdn=nf=-30,acompressor=threshold=-20dB:ratio=3:attack=5:release=120,loudnorm=I=-16:TP=-2" \
  public/audio/voice.wav
echo "wrote public/app/voice.mp4 and public/audio/voice.wav"
