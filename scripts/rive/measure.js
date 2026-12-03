// Writes a labelled coordinate grid over a sprite so landmarks can be read off
// it directly, and optionally overlays a rig's bones to check their placement.
//
//   node measure.js <sprite.png> [out.png] [RIG=./rig_write]
const { execFileSync } = require('child_process');
const path = require('path');

const src = process.argv[2];
const out = process.argv[3] || 'grid.png';
if (!src) {
  console.error('usage: node measure.js <sprite.png> [out.png]   (env RIG to overlay a rig)');
  process.exit(1);
}

let overlay = [];
if (process.env.RIG) {
  const rig = require(process.env.RIG);
  for (const b of rig.BONES) {
    const s = b.shape;
    const seg = s.t === 'capsule' ? [s.a, s.b]
      : s.t === 'disc' ? [s.c, s.c]
      : [s.c, s.c];
    overlay.push({ name: b.name, pivot: b.pivot, a: seg[0], b: seg[1], r: s.r });
  }
}

const py = `
import json, sys
from PIL import Image, ImageDraw
im = Image.open(${JSON.stringify(src)}).convert("RGBA")
bg = Image.new("RGBA", im.size, (255, 255, 255, 255))
c = Image.alpha_composite(bg, im).convert("RGB")
d = ImageDraw.Draw(c)
W, H = im.size
for x in range(0, W + 1, 64):
    d.line([(x, 0), (x, H)], fill=(0, 180, 255), width=1)
    d.text((x + 3, 3), str(x), fill=(200, 0, 0))
for y in range(0, H + 1, 64):
    d.line([(0, y), (W, y)], fill=(0, 180, 255), width=1)
    d.text((3, y + 3), str(y), fill=(200, 0, 0))
for o in json.loads(${JSON.stringify(JSON.stringify(overlay))}):
    ax, ay = o["a"]; bx, by = o["b"]; px, py_ = o["pivot"]; r = o["r"]
    d.line([(ax, ay), (bx, by)], fill=(255, 0, 128), width=3)
    d.ellipse([px - 6, py_ - 6, px + 6, py_ + 6], outline=(0, 200, 0), width=3)
    d.ellipse([ax - r, ay - r, ax + r, ay + r], outline=(255, 0, 128))
    d.text((px + 8, py_ - 14), o["name"], fill=(0, 120, 0))
c.save(${JSON.stringify(out)})
print("wrote", ${JSON.stringify(out)}, im.size)
`;
console.log(execFileSync('python3', ['-c', py], { encoding: 'utf8' }).trim());
