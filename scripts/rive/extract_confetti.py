"""Extract Dr Vix from the confetti artwork.

The source ships on a *baked* checkerboard (fake transparency) and has its
confetti painted in. This:
  1. removes the checkerboard, producing genuine alpha,
  2. removes the loose confetti (animated vector confetti replaces it),
  3. reports the confetti's actual colours so the particles can match the art.

The character's own pixels are never altered - only masked.
"""
import sys, json, collections
from collections import deque
from PIL import Image, ImageFilter

SRC = sys.argv[1]
OUT = sys.argv[2]
OUT_COLORS = sys.argv[3] if len(sys.argv) > 3 else None

im = Image.open(SRC).convert("RGB")
W, H = im.size
px = im.load()
N = W * H
idx = lambda x, y: y * W + x

# --- 1. background candidates: neutral greys in the checkerboard's range.
# The lower bound reaches well below the board's own shades so the contact
# shadow - which is a grey wash painted *over* the board - is included too.
CHECK_LO, CHECK_HI = 150, 255
cand = bytearray(N)
for y in range(H):
    base = y * W
    for x in range(W):
        r, g, b = px[x, y]
        if CHECK_LO <= r <= CHECK_HI and abs(r - g) < 5 and abs(g - b) < 5 and abs(r - b) < 5:
            cand[base + x] = 1

# --- 1b. tell the checkerboard apart from the (also near-white) coat.
# Recover the board's real period/phase from a clean border scanline, then
# require a pixel to match its EXPECTED shade *and* have half-period neighbours
# matching the opposite shade. The coat is flat, so its neighbours never do -
# a plain "differs from its neighbour" test punches holes in the coat instead.
lum = bytearray(N)
for y in range(H):
    base = y * W
    for x in range(W):
        lum[base + x] = px[x, y][0]

def fit_period(vals):
    """Period/phase of the checker edges along a scanline. Confetti crossing the
    line adds spurious edges, so index each edge by the MEDIAN spacing and drop
    any that don't sit on the resulting lattice before least-squares fitting."""
    tr = [i for i in range(1, len(vals)) if abs(vals[i] - vals[i - 1]) > 6]
    if len(tr) < 5:
        return None
    diffs = sorted(tr[i + 1] - tr[i] for i in range(len(tr) - 1))
    med = diffs[len(diffs) // 2]
    if med < 6:                                  # spacing too small to be the board
        med = max(d for d in diffs)
    ks, ts = [], []
    for t in tr:
        k = round((t - tr[0]) / med)
        if abs((t - tr[0]) - k * med) <= 2.5:    # on the lattice
            ks.append(k); ts.append(t)
    if len(ks) < 4:
        return None
    n = len(ks)
    sk, st = sum(ks), sum(ts)
    skk = sum(i * i for i in ks)
    skt = sum(i * t for i, t in zip(ks, ts))
    den = n * skk - sk * sk
    if den == 0:
        return None
    p = (n * skt - sk * st) / den
    ph = (st - p * sk) / n
    return p, ph

fx = fit_period([lum[4 * W + x] for x in range(min(W, 600))])
fy = fit_period([lum[y * W + 4] for y in range(min(H, 600))])
PX, PHX = fx if fx else (23.364, 0.0)
PY, PHY = fy if fy else (23.364, 0.0)
LIGHT, DARK = 254, 240
TOL = 5
# parity that corresponds to the light shade, taken from the corner pixel
import math
par0 = (math.floor((0 - PHX) / PX) + math.floor((0 - PHY) / PY)) % 2
light_par = par0 if abs(lum[0] - LIGHT) < abs(lum[0] - DARK) else 1 - par0
print(f"checker period {PX:.3f}x{PY:.3f} phase {PHX:.2f},{PHY:.2f}")

def expected(x, y):
    par = (math.floor((x - PHX) / PX) + math.floor((y - PHY) / PY)) % 2
    return LIGHT if par == light_par else DARK

matches = bytearray(N)
for y in range(H):
    base = y * W
    for x in range(W):
        i = base + x
        if cand[i] and abs(lum[i] - expected(x, y)) <= TOL:
            matches[i] = 1

# --- 2. true background = candidates reachable from the border.
# The coat is also near-white but is sealed inside dark outlines, so it never
# connects to the edge and survives.
bg = bytearray(N)
dq = deque()
for x in range(W):
    for y in (0, H - 1):
        i = idx(x, y)
        if cand[i] and not bg[i]:
            bg[i] = 1; dq.append(i)
for y in range(H):
    for x in (0, W - 1):
        i = idx(x, y)
        if cand[i] and not bg[i]:
            bg[i] = 1; dq.append(i)
while dq:
    i = dq.popleft()
    x = i % W; y = i // W
    if x > 0 and cand[i - 1] and not bg[i - 1]: bg[i - 1] = 1; dq.append(i - 1)
    if x < W - 1 and cand[i + 1] and not bg[i + 1]: bg[i + 1] = 1; dq.append(i + 1)
    if y > 0 and cand[i - W] and not bg[i - W]: bg[i - W] = 1; dq.append(i - W)
    if y < H - 1 and cand[i + W] and not bg[i + W]: bg[i + W] = 1; dq.append(i + W)

# --- 2b. enclosed checkerboard (e.g. the gap between the legs) never reaches
# the border. Decide per REGION, not per pixel: a real board matches the
# synthesized pattern almost everywhere, whereas the soft-shaded coat only
# aligns in patches. Judging whole regions is what keeps the coat intact.
seen = bytearray(N)
enclosed_removed = 0
for s in range(N):
    if bg[s] or seen[s] or not cand[s]:
        continue
    region = []
    seen[s] = 1
    dq.append(s)
    while dq:
        i = dq.popleft()
        region.append(i)
        x = i % W; y = i // W
        for j, ok in ((i - 1, x > 0), (i + 1, x < W - 1), (i - W, y > 0), (i + W, y < H - 1)):
            if ok and cand[j] and not bg[j] and not seen[j]:
                seen[j] = 1; dq.append(j)
    if len(region) < 200:
        continue
    rate = sum(matches[i] for i in region) / len(region)
    if rate > 0.80:
        for i in region:
            bg[i] = 1
        enclosed_removed += 1
print(f"enclosed checker regions removed: {enclosed_removed}")

# --- 3. label foreground components; the character is by far the largest
label = [0] * N
comps = []          # (size, minx, miny, maxx, maxy, seed)
cur = 0
for s in range(N):
    if bg[s] or label[s]:
        continue
    cur += 1
    size = 0
    minx = maxx = s % W; miny = maxy = s // W
    label[s] = cur
    dq.append(s)
    while dq:
        i = dq.popleft()
        size += 1
        x = i % W; y = i // W
        if x < minx: minx = x
        if x > maxx: maxx = x
        if y < miny: miny = y
        if y > maxy: maxy = y
        for j, ok in ((i - 1, x > 0), (i + 1, x < W - 1), (i - W, y > 0), (i + W, y < H - 1)):
            if ok and not bg[j] and not label[j]:
                label[j] = cur; dq.append(j)
    comps.append((size, minx, miny, maxx, maxy, s))

comps.sort(reverse=True)
main = label[comps[0][5]]
print(f"foreground components: {len(comps)}   character = {comps[0][0]} px "
      f"bbox {comps[0][1]},{comps[0][2]}..{comps[0][3]},{comps[0][4]}")

# --- 4. sample the removed confetti's colours (for the vector particles)
buckets = collections.Counter()
for size, minx, miny, maxx, maxy, seed in comps[1:]:
    if size < 40:
        continue
    x, y = seed % W, seed // W
    cx, cy = (minx + maxx) // 2, (miny + maxy) // 2
    r, g, b = px[cx, cy]
    if max(r, g, b) - min(r, g, b) < 25:      # skip greys/outline fragments
        continue
    buckets[(r // 24 * 24, g // 24 * 24, b // 24 * 24)] += size
confetti_colors = [f"#{r:02X}{g:02X}{b:02X}" for (r, g, b), _ in buckets.most_common(14)]
print("confetti pieces removed:", sum(1 for c in comps[1:] if c[0] >= 40))
print("sampled colours:", " ".join(confetti_colors))

# --- 5. character mask: eroded a touch so the anti-aliased light fringe from
# the checkerboard is cut away, then feathered.
mask = Image.new("L", (W, H), 0)
mp = mask.load()
for i in range(N):
    if label[i] == main:
        mp[i % W, i // W] = 255
mask = mask.filter(ImageFilter.MinFilter(3))          # erode 1px
mask = mask.filter(ImageFilter.GaussianBlur(0.6))     # feather

# --- 6. recover the contact shadow. Over background the image is the board
# darkened by a grey wash: observed = (1 - a) * expected, so a = (E - O) / E.
# That inverts exactly, giving a genuinely transparent soft shadow instead of
# a grey patch welded to a fake checkerboard.
# Reference brightness is taken as the local MAX over a bit more than one
# square, which lands on the light square in that neighbourhood - i.e. 254
# scaled by the shadow. Using a local max rather than the synthesized phase
# avoids sub-pixel phase error lighting up every square edge as a grid.
ref_src = Image.new("L", (W, H), LIGHT)
rp = ref_src.load()
for y in range(H):
    base = y * W
    for x in range(W):
        rp[x, y] = lum[base + x] if bg[base + x] else LIGHT
ref = ref_src.filter(ImageFilter.MaxFilter(27))
refp = ref.load()

shadow = Image.new("L", (W, H), 0)
sp = shadow.load()
shadow_px = 0
for y in range(H):
    base = y * W
    for x in range(W):
        if not bg[base + x]:
            continue
        a = 1.0 - refp[x, y] / LIGHT
        if a > 0.035:
            sp[x, y] = int(min(1.0, a) * 255)
            shadow_px += 1
shadow = shadow.filter(ImageFilter.GaussianBlur(2.0))
print(f"contact shadow recovered: {shadow_px} px")

out = Image.new("RGBA", (W, H), (0, 0, 0, 0))
op = out.load()
mk = mask.load(); sh = shadow.load()
for y in range(H):
    for x in range(W):
        m = mk[x, y]
        if m:
            r, g, b = px[x, y]
            s = sh[x, y]
            op[x, y] = (r, g, b, m if m >= s else s)
        elif sh[x, y]:
            op[x, y] = (0, 0, 0, sh[x, y])
out.save(OUT, "PNG", optimize=True)
bbox = mask.point(lambda v: 255 if v > 2 else 0).getbbox()
print(f"wrote {OUT}  size {W}x{H}  content bbox {bbox}")

if OUT_COLORS:
    json.dump({"colors": confetti_colors, "bbox": bbox, "size": [W, H]},
              open(OUT_COLORS, "w"), indent=1)
