# Dr Vix `Success_Celebration` — build notes

## What shipped

`Cortex/Animations/DrVix_Success.riv` — 1.23 MB (texture 897 KB + rig 335 KB)
`Cortex/Animations/DrVix_Success_lite.riv` — 735 KB (same rig, 62% texture)

Artboard `DrVix` 1254×1254 · one timeline `Success_Celebration` · 60 fps ·
300 frames (5.000 s) · `loop = 1` · transparent · no state machine.

## The source art needed real work first

Unlike the other two poses, this artwork was **not** usable as supplied:

1. It ships on a **baked checkerboard** — fake transparency painted into the
   pixels (alpha was fully opaque), not actual transparency.
2. Its **confetti is painted into the illustration**, which is incompatible
   with animating confetti independently.

`extract_confetti.py` handles both, and never touches the character's own
pixels — it only builds a mask:

- Recovers the board's real period and phase by least-squares fitting the edges
  along a clean scanline (confetti crossing the line adds spurious edges, so
  they're rejected against the median spacing first).
- Flood-fills the board from the border. The coat is also near-white but is
  sealed inside dark outlines, so it never connects to the edge and survives.
  A per-pixel "is this checkerboard?" test does **not** work here — the coat's
  soft shading spans both board shades and gets punched full of holes.
- Removes the loose confetti as connected components: the character is one
  large blob (512k px), every confetti piece is a small isolated one. 55 pieces
  removed.
- **Un-mattes the contact shadow.** The shadow is a grey wash over the board, so
  `observed = (1 - a) * expected` inverts to give real alpha. The reference
  brightness is a local max over slightly more than one square, which avoids
  sub-pixel phase error lighting up every square edge as a grid.
- Reports the artwork's own confetti colours, which the vector particles use.

## Approach

Character: same technique as the other two poses (see `NOTES.md`) — the sprite
is imported whole and deformed by a skinned mesh, 3,388 vertices / 6,360
triangles, **18 bones**, hierarchy composed analytically and baked.

Confetti: **32 real Rive vector shapes**, not sprite pixels. Each piece is a
`Shape` with a `Rectangle` (strip), rounded `Rectangle` (ribbon) or `Ellipse`
(circle), a `Fill` and a `SolidColor`. Pieces flagged `behind` are emitted
before the sprite and the rest after it, so the burst has depth — drawables
paint in the order they appear.

Each particle animates independently on x, y, rotation, scaleX and opacity:

- launch angle spread 104° with per-piece speed 430–970 px/s
- velocity bleeds off exponentially (per-piece drag) so nothing follows a clean
  parabola — uniform gravity reads as fake
- per-piece sway, spin rate and phase
- `scaleX` swinging through zero fakes the piece turning edge-on (flutter)
- staggered fade-outs, 0.55–1.30 s

Every particle is a pure function of time and returns to the muzzle **fully
transparent** before the loop closes, which is what makes the seam exact.

## Spec compliance

| Requirement | Measured |
| --- | --- |
| 4–6 s, 60 fps | 5.000 s, 300 frames |
| Seamless loop | bones **0.00e+0 px**, particles **0.00e+0**, particle opacity at the seam **0.00e+0** |
| Anticipation, cannon tilts back | wind-up 0.45–0.80 s |
| Body leans back 2–3° | torso −2.60° |
| Pop at 0.8–1.2 s | fires at 0.85 s |
| Quick recoil from the left arm | damped ring-down, arm ±4.2° → cannon ±12.9° |
| Body bounce + head lift | 5 px bounce, damped |
| Head ≤ ~3° | −3.05°..+1.50° |
| One small "yes!" gesture | two pumps 1.45–2.45 s, paw ±8.8° |
| Tiny happy nod | one lobe at 2.62 s |
| Breathing, chest ~2%, 2–3 px rise | 2.0% scale, 2.5 px, 2 breaths per loop |
| Tail idle + one larger swish | idle ±3.4°, celebratory boost to ±12° at the tip |
| Ears/hair delayed | 85 ms / 65 ms lag |
| Stethoscope delayed, damped | ±2.7°, lagged off the bounce and recoil |
| Confetti: ribbons, rectangles, circles | 3 kinds, 12 colours sampled from the art |
| Varied speeds/rotations/flutter/trajectories | per-piece drag, spin, sway, flutter phase |
| Confetti gone by ~4.8 s | last piece fades out by 4.13 s |
| Wink preserved, only open eye animates | yes |
| One blink after the celebration | at 4.05 s, 9 frames of movement |

## Known limitation — the blink

Unchanged from the other two poses: **the blink is a fast partial close (~42%)**,
not a full lid close, because the rigid monocle ring sits close to the eye edge
and anything deeper visibly ovalises it. Fix is the same — eye and eyelid as
separate layers, or a 2-frame eye sprite. See `NOTES.md`.

## Integration

No state machine; play the timeline directly.

```swift
RiveViewModel(fileName: "DrVix_Success", animationName: "Success_Celebration").view()
```
```kotlin
RiveAnimationView(context).apply { setRiveResource(R.raw.drvix_success, animationName = "Success_Celebration") }
```
```dart
RiveAnimation.asset('assets/DrVix_Success.riv', animations: ['Success_Celebration'])
```

It loops on its own (`loopValue = 1`). For a one-shot success moment, play it
once and stop rather than wrapping it in a loop controller.

## Rebuilding

```bash
npm install @rive-app/canvas-advanced @rive-app/webgl2-advanced
python3 extract_confetti.py "~/Downloads/Dr. Vix poses/ChatGPT Image Jun 23, 2026, 11_41_38 PM.png" vix-confetti.png confetti_colors.json
python3 prep.py vix-confetti.png vixc_crop.png alpha.raw metac.json 1.0
ASSET=vixc_crop.png META=metac.json RIG=./rig_celebrate OUT=DrVix_Success.riv node build.js
node validate.js DrVix_Success.riv && RIG=./rig_celebrate node analyze.js
```

Character timing lives in `rig_celebrate.js` (`anticip`, `recoil`, `bounce`,
`yes`, `NODS`, `tailBoost`, `BLINK_AT`). The burst lives in `confetti.js`
(`FIRE_ANGLE`, `SPREAD`, speed/drag/size ranges, `COLORS`, particle count in
`rig_celebrate.js`'s `confetti.build(32)`). `MUZZLE` there must stay in step
with `LANDMARKS.cannonMouth`.
