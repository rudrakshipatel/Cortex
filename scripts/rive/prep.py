"""Prepare the sprite: crop to content, recompress, and dump the alpha mask.
The artwork itself is never altered - only cropped (lossless) and re-encoded."""
import json, sys
from PIL import Image

SRC = sys.argv[1]
OUT_PNG = sys.argv[2]
OUT_ALPHA = sys.argv[3]
OUT_META = sys.argv[4]

im = Image.open(SRC).convert("RGBA")
W, H = im.size
alpha = im.split()[3]

# Full-resolution alpha mask (used to cull mesh quads over empty space).
with open(OUT_ALPHA, "wb") as f:
    f.write(alpha.tobytes())

# Content bounds, then a small pad so soft edges are never clipped.
bbox = alpha.point(lambda v: 255 if v > 2 else 0).getbbox()
PAD = 4
cx0 = max(0, bbox[0] - PAD); cy0 = max(0, bbox[1] - PAD)
cx1 = min(W, bbox[2] + PAD); cy1 = min(H, bbox[3] + PAD)

crop = im.crop((cx0, cy0, cx1, cy1))
# Optional downscale for a lighter asset. The mesh uses normalised UVs, so the
# rig is unaffected - only the texture resolution changes.
SCALE = float(sys.argv[5]) if len(sys.argv) > 5 else 1.0
if SCALE != 1.0:
    crop = crop.resize((max(1, round(crop.width * SCALE)),
                        max(1, round(crop.height * SCALE))), Image.LANCZOS)
crop.save(OUT_PNG, "PNG", optimize=True)

meta = {
    "srcW": W, "srcH": H,
    "crop": [cx0, cy0, cx1, cy1],
    # geometry of the crop in artboard space (unscaled) ...
    "cropW": cx1 - cx0, "cropH": cy1 - cy0,
    # ... and the actual pixel size of the encoded texture
    "texW": crop.width, "texH": crop.height,
    "contentBBox": list(bbox),
}
with open(OUT_META, "w") as f:
    json.dump(meta, f, indent=2)

import os
print(json.dumps({**meta,
                  "srcBytes": os.path.getsize(SRC),
                  "cropBytes": os.path.getsize(OUT_PNG)}, indent=2))
