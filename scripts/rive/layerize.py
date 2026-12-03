"""Cut limbs out of a flat character PNG into rigid, separately-riggable layers.

Each limb is a polyline through its joints with per-segment radii. A pixel is
assigned to the highest-z segment whose capsule covers it (so the visually-top
piece owns overlaps), the limb is removed from the body, and the hole it leaves
inside the body silhouette is filled from neighbouring body pixels. Every
segment becomes a rigid cutout the rig rotates about its joint - no mesh warp.

Config JSON:
{
  "src": "vix-x.png", "out_prefix": "x",
  "limbs": [
    { "joints": [[..],[..],[..]], "shoulder_overlap": 20, "seam_overlap": 30,
      "segments": [ {"name":"armA","r":86,"z":20}, {"name":"armP","r":90,"z":30,"tipextend":30} ] }
  ]
}
Legacy single-limb configs (top-level joints/segments) are also accepted.
z defaults to draw order; higher z draws on top AND wins overlap assignment.
"""
import sys, json, math
from collections import deque
from PIL import Image, ImageFilter

cfg = json.load(open(sys.argv[1]))
im = Image.open(cfg['src']).convert('RGBA')
W, H = im.size
px = im.load()
N = W * H
alpha = [px[x, y][3] for y in range(H) for x in range(W)]
OPA = 8

limbs_cfg = cfg.get('limbs')
if not limbs_cfg:
    limbs_cfg = [{'joints': cfg['joints'], 'segments': cfg['segments'],
                  'shoulder_overlap': cfg.get('shoulder_overlap', 10),
                  'seam_overlap': cfg.get('seam_overlap', 14)}]

# Build a flat list of segments with geometry helpers.
segs = []            # each: dict(name, r, z, tipextend, limb, k, arc0, seglen, J, shoulder gate)
zc = 0
for li, lc in enumerate(limbs_cfg):
    J = [tuple(map(float, p)) for p in lc['joints']]
    SEG = lc['segments']
    assert len(SEG) == len(J) - 1, f"limb {li}: segments must be joints-1"
    seglen = [math.dist(J[i], J[i + 1]) for i in range(len(J) - 1)]
    arc0 = [0.0]
    for l in seglen:
        arc0.append(arc0[-1] + l)
    sx, sy = J[0]; ex, ey = J[1]
    adx, ady = ex - sx, ey - sy
    al = math.hypot(adx, ady); adx, ady = adx / al, ady / al
    sh_over = lc.get('shoulder_overlap', 10)
    seam = lc.get('seam_overlap', 14)
    for k, s in enumerate(SEG):
        zc += 10
        segs.append({
            'name': s['name'], 'r': s['r'], 'z': s.get('z', zc),
            'tip': s.get('tipextend', 0), 'limb': li, 'k': k,
            'J': J, 'arc0': arc0, 'total': arc0[-1],
            'sx': sx, 'sy': sy, 'adx': adx, 'ady': ady, 'sh_over': sh_over,
            'seam': seam, 'nseg': len(SEG),
            'lo': arc0[k], 'hi': arc0[k + 1], 'pivot': J[k], 'tipjoint': J[k + 1],
        })

def proj_to_limb(J, arc0, qx, qy):
    best = None
    for i in range(len(J) - 1):
        ax, ay = J[i]; bx, by = J[i + 1]
        dx, dy = bx - ax, by - ay
        L2 = dx * dx + dy * dy
        t = 0.0 if L2 == 0 else ((qx - ax) * dx + (qy - ay) * dy) / L2
        tc = max(0.0, min(1.0, t))
        cx, cy = ax + tc * dx, ay + tc * dy
        d = math.hypot(qx - cx, qy - cy)
        s = arc0[i] + tc * math.sqrt(L2)
        if best is None or d < best[0]:
            best = (d, s, i)
    return best

# distance from a pixel to a specific segment's ownership region (or None if outside)
def seg_contains(sg, x, y):
    along = (x - sg['sx']) * sg['adx'] + (y - sg['sy']) * sg['ady']
    if along < -sg['sh_over']:
        return None
    d, s, i = proj_to_limb(sg['J'], sg['arc0'], x, y)
    if d > sg['r']:
        return None
    lo = sg['lo'] - (sg['seam'] if sg['k'] > 0 else 0)
    hi = sg['hi'] + (sg['seam'] if sg['k'] < sg['nseg'] - 1 else sg['tip'] + 40)
    if not (lo <= s <= hi):
        return None
    return d

# --- assign each opaque pixel to the highest-z segment that covers it
owner = [-1] * N     # index into segs
for y in range(H):
    for x in range(W):
        i = y * W + x
        if alpha[i] <= OPA:
            continue
        best = None
        for si, sg in enumerate(segs):
            d = seg_contains(sg, x, y)
            if d is None:
                continue
            key = (sg['z'], -d)
            if best is None or key > best[0]:
                best = (key, si)
        if best is not None:
            owner[i] = best[1]

# --- write cutouts, GROUPED BY NAME (segments sharing a name -> one rigid layer,
# e.g. a magnifying glass cut as a lens disc + a thin handle capsule). The layer
# pivot is the first-defined segment's joint (put the rotation joint first).
# FEATHER softens the INTERNAL cut edges (where a piece was sliced from the body
# or a neighbour) so seams blend when the limb moves, while the character's true
# outline stays crisp (we multiply the feathered cut-mask by the source alpha).
FEATHER = cfg.get('feather', 2.0)
removed = bytearray(N)
groups = {}          # name -> {mask(L), bbox, zmin, pivot, tip}
for si, sg in enumerate(segs):
    g = groups.get(sg['name'])
    if g is None:
        g = {'mask': Image.new('L', (W, H), 0),
             'bbox': [10**9, 10**9, -1, -1], 'zmin': sg['z'],
             'pivot': sg['pivot'], 'tip': sg['tipjoint']}
        groups[sg['name']] = g
    g['zmin'] = min(g['zmin'], sg['z'])
    gm = g['mask'].load()
    for y in range(H):
        for x in range(W):
            i = y * W + x
            if alpha[i] <= OPA:
                continue
            if seg_contains(sg, x, y) is None:
                continue
            gm[x, y] = 255
            if owner[i] == si:
                removed[i] = 1
            b = g['bbox']
            b[0] = min(b[0], x); b[1] = min(b[1], y)
            b[2] = max(b[2], x); b[3] = max(b[3], y)

layers = []
for name in sorted(groups, key=lambda n: groups[n]['zmin']):   # draw order = z asc
    g = groups[name]
    pad = 3 + int(FEATHER * 2 + 1)
    bx0 = max(0, g['bbox'][0] - pad); by0 = max(0, g['bbox'][1] - pad)
    bx1 = min(W, g['bbox'][2] + 1 + pad); by1 = min(H, g['bbox'][3] + 1 + pad)
    # feather the cut mask, then gate by the source alpha so the real silhouette
    # keeps its crisp anti-aliased edge and only interior seams go soft.
    feath = g['mask'].filter(ImageFilter.GaussianBlur(FEATHER)).load()
    crop = Image.new('RGBA', (bx1 - bx0, by1 - by0), (0, 0, 0, 0))
    cp = crop.load()
    for y in range(by0, by1):
        for x in range(bx0, bx1):
            i = y * W + x
            sa = alpha[i]
            if sa <= 0:
                continue
            a = feath[x, y] * sa // 255
            if a <= 0:
                continue
            r, gr, b8, _ = px[x, y]
            cp[x - bx0, y - by0] = (r, gr, b8, a)
    fn = f"{cfg['out_prefix']}_{name}.png"
    crop.save(fn, 'PNG', optimize=True)
    layers.append({'name': name, 'file': fn, 'z': g['zmin'],
                   'crop': [bx0, by0, bx1, by1], 'w': bx1 - bx0, 'h': by1 - by0,
                   'pivot': [round(g['pivot'][0], 1), round(g['pivot'][1], 1)],
                   'tip': [round(g['tip'][0], 1), round(g['tip'][1], 1)]})
    print(f"  {name:9} z{g['zmin']:<3}  crop {bx0},{by0}..{bx1},{by1}")

# --- body: original minus removed pixels, then fill interior holes
body = im.copy(); bp = body.load()
for i in range(N):
    if removed[i]:
        bp[i % W, i // W] = (0, 0, 0, 0)
op = [1 if bp[x, y][3] > OPA else 0 for y in range(H) for x in range(W)]
ext = bytearray(N); dq = deque()
for x in range(W):
    for y in (0, H - 1):
        i = y * W + x
        if not op[i] and not ext[i]: ext[i] = 1; dq.append(i)
for y in range(H):
    for x in (0, W - 1):
        i = y * W + x
        if not op[i] and not ext[i]: ext[i] = 1; dq.append(i)
while dq:
    i = dq.popleft(); x = i % W; y = i // W
    for j, ok in ((i-1,x>0),(i+1,x<W-1),(i-W,y>0),(i+W,y<H-1)):
        if ok and not op[j] and not ext[j]: ext[j] = 1; dq.append(j)
cur = set(i for i in range(N) if not op[i] and not ext[i])
print(f"  body interior holes to fill: {len(cur)}")
guard = 0
while cur and guard < 400:
    guard += 1; nextset = set()
    for i in list(cur):
        x = i % W; y = i // W; acc = [0, 0, 0, 0]; n = 0
        for j, ok in ((i-1,x>0),(i+1,x<W-1),(i-W,y>0),(i+W,y<H-1),
                      (i-W-1,x>0 and y>0),(i-W+1,x<W-1 and y>0),
                      (i+W-1,x>0 and y<H-1),(i+W+1,x<W-1 and y<H-1)):
            if ok and op[j]:
                c = bp[j % W, j // W]; acc[0]+=c[0];acc[1]+=c[1];acc[2]+=c[2];acc[3]+=c[3];n+=1
        if n >= 2:
            bp[x, y] = (acc[0]//n, acc[1]//n, acc[2]//n, 255); op[i] = 1
        else:
            nextset.add(i)
    if len(nextset) == len(cur):
        for i in nextset: bp[i % W, i // W] = (240, 240, 240, 255)
        break
    cur = nextset
bodyfn = f"{cfg['out_prefix']}_body.png"
body.save(bodyfn, 'PNG', optimize=True)
print(f"  wrote {bodyfn}")

# --- debug visualisation
dbg = Image.new('RGBA', (W, H), (30, 30, 30, 255)); dd = dbg.load()
COLS = [(255,90,90),(90,200,90),(90,150,255),(230,200,60),(200,90,220),(90,220,220),(240,140,60)]
for y in range(H):
    for x in range(W):
        i = y*W+x
        if alpha[i] <= OPA: continue
        if owner[i] >= 0:
            c = COLS[owner[i] % len(COLS)]; dd[x,y] = (c[0],c[1],c[2],255)
        else:
            r,g,b,a = px[x,y]; dd[x,y] = (r//2,g//2,b//2,255)
dbg.save(f"{cfg['out_prefix']}_debug.png")

meta = {'src': cfg['src'], 'size': [W, H], 'body': bodyfn, 'layers': layers}
json.dump(meta, open(f"{cfg['out_prefix']}_layers.json", 'w'), indent=1)
print(f"wrote {cfg['out_prefix']}_layers.json  ({len(layers)} layers + body)")
