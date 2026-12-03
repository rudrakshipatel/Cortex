#!/usr/bin/env bash
# Finish the Remotion render: bake the poster in as frame 0 (replaces the frame,
# doesn't add one) and normalise loudness to -14 LUFS / -1 dBTP for social.
set -euo pipefail
cd "$(dirname "$0")/.."
RAW=out/cortex-intro-raw.mp4
POSTER_FRAME=${POSTER_FRAME:-1040}
ffmpeg -v error -y -i "$RAW" -vf "select=eq(n\,$POSTER_FRAME)" -frames:v 1 out/poster.png
ffmpeg -v error -y -i out/poster.png -q:v 2 Cortex_Intro_Reel_poster.jpg
M=$(ffmpeg -hide_banner -i "$RAW" -af loudnorm=I=-14:TP=-1:LRA=11:print_format=json -f null - 2>&1 | sed -n '/^{/,/^}/p')
get(){ echo "$M" | grep "\"$1\"" | sed -E 's/.*: "([^"]+)".*/\1/'; }
ffmpeg -v error -y -i "$RAW" -i out/poster.png \
  -filter_complex "[0:v][1:v]overlay=0:0:enable='eq(n\,0)',format=yuv420p[v]" -map "[v]" -map 0:a \
  -c:v libx264 -profile:v high -level 4.2 -crf 17 -preset slow -r 30 -g 60 -bf 2 -movflags +faststart \
  -c:a aac -b:a 320k -ar 48000 -shortest \
  -af "loudnorm=I=-14:TP=-1:LRA=11:measured_I=$(get input_i):measured_TP=$(get input_tp):measured_LRA=$(get input_lra):measured_thresh=$(get input_thresh):offset=$(get target_offset):linear=true" \
  Cortex_Intro_Reel_1080x1920.mp4
echo "wrote Cortex_Intro_Reel_1080x1920.mp4"
