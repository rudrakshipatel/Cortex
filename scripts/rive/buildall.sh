#!/bin/bash
# Rebuild all seven layered animations (full + lite) with the dialed-back motion.
set -e
cd "$(dirname "$0")"
DST=../../Cortex/Animations

# pose:  rig  body_png  layers_json  out_name
poses=(
  "rig|wave_body.png|wave_layers.json|DrVix_Idle_Wave"
  "rig_write|write_body.png|write_layers.json|DrVix_Idle_Write"
  "rig_thumbsup|thumbsup_body.png|thumbsup_layers.json|DrVix_Thumbs_Up"
  "rig_celebrate|celebrate_body.png|celebrate_layers.json|DrVix_Success"
  "rig_tryagain|tryagain_body.png|tryagain_layers.json|DrVix_Try_Again"
  "rig_tailwag|tailwag_body.png|tailwag_layers.json|DrVix_Happy_Tail_Wag"
  "rig_clap|clap_body.png|clap_layers.json|DrVix_Success_Clap"
)

for p in "${poses[@]}"; do
  IFS='|' read -r rig body layers out <<< "$p"
  echo "=== $out ==="
  # full
  python3 prep.py "$body" _b.png alpha.raw _m.json 1.0 >/dev/null
  ASSET=_b.png META=_m.json RIG="./$rig" LAYERS_FILE="$layers" OUT="$out.riv" node build.js >/dev/null
  node validate.js "$out.riv" 2>&1 | grep -q "^OK" && echo "  full OK" || { echo "  FULL FAILED"; exit 1; }
  cp "$out.riv" "$DST/$out.riv"
  # lite
  python3 prep.py "$body" _bl.png alpha.raw _ml.json 0.62 >/dev/null
  ASSET=_bl.png META=_ml.json RIG="./$rig" LAYERS_FILE="$layers" OUT="${out}_lite.riv" node build.js >/dev/null
  node validate.js "${out}_lite.riv" 2>&1 | grep -q "^OK" && echo "  lite OK" || { echo "  LITE FAILED"; exit 1; }
  cp "${out}_lite.riv" "$DST/${out}_lite.riv"
  cp "$out.riv" "$out.riv.tmp" && mv "$out.riv.tmp" "$out.riv"   # keep local copy for gallery
done
echo "ALL SHIPPED"
