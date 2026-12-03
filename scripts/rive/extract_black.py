"""Extract Dr Vix from a solid-black-background illustration.

The character's own pixels are never altered - only a mask is built. The
contact shadow (a soft grey ellipse painted on the black) is recovered as a
semi-transparent black shape so the asset keeps its shadow like its siblings.
"""
import sys, os
from collections import deque
from PIL import Image, ImageFilter

SRC = sys.argv[1]
OUT = sys.argv[2]
# Which detached shapes to keep alongside the character (emphasis marks, "hmm"
# squiggles, ...). Defaults suit strongly-coloured marks; override via env for
# low-saturation ones. e.g. MARK_MIN=450 MARK_SAT=15 for grey squiggle lines.
KEEP_MIN = int(os.environ.get("MARK_MIN", 800))
KEEP_SAT = int(os.environ.get("MARK_SAT", 100))

im = Image.open(SRC).convert("RGB")
W, H = im.size
px = im.load()
N = W * H
idx = lambda x, y: y * W + x
lum = bytearray(N)
sat = bytearray(N)
for y in range(H):
    base = y * W
    for x in range(W):
        r, g, b = px[x, y]
        lum[base + x] = (r + g + b) // 3
        sat[base + x] = max(r, g, b) - min(r, g, b)

# --- 1. background = near-black neutral pixels reachable from the border.
# The dark-brown outline jumps to lum>=14 with a warm tint, so an lum<9 / low
# saturation gate stops cleanly at it; enclosed dark areas (the v-neck, inner
# ear) never connect to the edge and survive.
BG_LUM = 9
BG_SAT = 6
def is_void(i):
    return lum[i] < BG_LUM and sat[i] < BG_SAT

bg = bytearray(N)
dq = deque()
for x in range(W):
    for y in (0, H - 1):
        i = idx(x, y)
        if is_void(i) and not bg[i]:
            bg[i] = 1; dq.append(i)
for y in range(H):
    for x in (0, W - 1):
        i = idx(x, y)
        if is_void(i) and not bg[i]:
            bg[i] = 1; dq.append(i)
while dq:
    i = dq.popleft()
    x = i % W; y = i // W
    for j, ok in ((i - 1, x > 0), (i + 1, x < W - 1), (i - W, y > 0), (i + W, y < H - 1)):
        if ok and is_void(j) and not bg[j]:
            bg[j] = 1; dq.append(j)

# --- 2. label components. Keep the character (largest) plus any large, strongly
# coloured detached shape - those are the yellow "emphasis" marks by the thumb,
# part of the illustration; low-saturation specks (matte crumbs) are dropped.
label = [0] * N
comps = []
cur = 0
for s in range(N):
    if bg[s] or label[s]:
        continue
    cur += 1
    size = 0
    satsum = 0
    label[s] = cur
    dq.append(s)
    while dq:
        i = dq.popleft()
        size += 1
        satsum += sat[i]
        x = i % W; y = i // W
        for j, ok in ((i - 1, x > 0), (i + 1, x < W - 1), (i - W, y > 0), (i + W, y < H - 1)):
            if not bg[j] and not label[j]:
                label[j] = cur; dq.append(j)
    comps.append((size, cur, satsum / size))
comps.sort(reverse=True)
main = comps[0][1]
keep = {main}
kept_marks = 0
for size, lab, avgsat in comps[1:]:
    if size >= KEEP_MIN and avgsat >= KEEP_SAT:
        keep.add(lab); kept_marks += 1
print(f"foreground components: {len(comps)}   character = {comps[0][0]} px   "
      f"emphasis marks kept: {kept_marks}")

# --- 3. character mask: eroded 1px (kills the dark matte fringe against black),
# then feathered.
mask = Image.new("L", (W, H), 0)
mp = mask.load()
for i in range(N):
    if label[i] in keep:
        mp[i % W, i // W] = 255
mask = mask.filter(ImageFilter.MinFilter(3)).filter(ImageFilter.GaussianBlur(0.6))

# --- 4. contact shadow. Every non-background, non-character pixel that is a
# dark neutral grey is shadow painted on the void; render it as semi-transparent
# black so on any real backdrop it reads as a soft contact shadow.
SHADOW_REF = 78.0
shadow = Image.new("L", (W, H), 0)
sp = shadow.load()
mk = mask.load()
shadow_px = 0
for y in range(H):
    base = y * W
    for x in range(W):
        i = base + x
        if bg[i] or label[i] in keep or mk[x, y] > 8:
            continue
        if sat[i] <= 26 and lum[i] < 96:
            a = min(1.0, lum[i] / SHADOW_REF)
            if a > 0.03:
                sp[x, y] = int(a * 255); shadow_px += 1
shadow = shadow.filter(ImageFilter.GaussianBlur(2.0))
print(f"contact shadow recovered: {shadow_px} px")

# --- 5. compose: character RGB where masked, black shadow elsewhere
out = Image.new("RGBA", (W, H), (0, 0, 0, 0))
op = out.load()
sh = shadow.load()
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
