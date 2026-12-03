# Dr Vix `Idle_Write` — build notes

## What shipped

`Cortex/Animations/DrVix_Idle_Write.riv` — 1.18 MB (texture 1.00 MB + rig 178 KB)
`Cortex/Animations/DrVix_Idle_Write_lite.riv` — 515 KB (same rig, 62% texture)

Artboard `DrVix` 1024×1024 · one timeline `Idle_Write` · 60 fps · 300 frames
(5.000 s) · `loop = 1` · transparent · no state machine.

Source art: `scripts/rive/vix-writing.png` (from `~/Downloads/Dr. Vix poses/`),
a clean 1024×1024 RGBA cutout — cropped to its content box and re-encoded only,
never edited.

## Approach

Same technique as `Idle_Wave` (see `NOTES.md` for the full rationale): the
sprite is imported whole and deformed by a skinned mesh rather than cut into
layers, so nothing behind the arm, clipboard or tail ever has to be repainted.

- 2,325 vertices / 4,388 triangles, non-uniform — dense over the eye, the
  writing hand and the pen, coarse over the coat. 2,194 of 2,744 quads kept.
- **17 bones**, flat `RootBone`s with anatomically correct pivots; the
  hierarchy is composed analytically and baked, so the pen genuinely inherits
  shoulder → elbow → wrist.
- 73 animated properties, 4,287 keyframes after tolerance-driven reduction.

## The writing motion

The stroke is mostly **travel along the page**, not a rocking pen — that was
the one thing that had to be tuned by eye. The first pass gave the pen ±5.7° of
rotation against only 3.4 px of reach, which read as fidgeting. Rebalanced to
21 px of travel against ±3° of tilt, it reads as note-taking.

Phases across the loop:

| time | |
| --- | --- |
| 0.00–0.30 | settle into the pose |
| 0.30–1.15 | 4 short strokes |
| 1.15–1.45 | pause (nod) |
| 1.45–2.35 | 4 strokes, amplitude ×0.88 |
| 2.35–2.60 | tiny reposition, pen lifts 1 px |
| 2.60–3.55 | 4 strokes, ×1.05 |
| 3.55–3.95 | pause (nod + blink) |
| 3.95–4.55 | 3 strokes, ×0.92 |
| 4.55–5.00 | lift and return to the start of the line |

The return at the end is itself a reposition rather than a rewind, so the loop
point reads as starting a new line.

## Spec compliance

| Requirement | Measured |
| --- | --- |
| 4–6 s, 60 fps | 5.000 s, 300 frames |
| Seamless loop | frame 0 vs 300 differ by **0.00e+0 px** |
| Motion from the shoulder, elbow flexes, wrist small | shoulder ±0.8°, elbow ±2.2°, wrist ±3.1° |
| Short strokes, not big lines | 21 px total pen travel; line advance 13 px |
| Pen stays close to the paper | max lift **1.0 px** |
| Occasional pause | 0.30 s / 0.25 s / 0.40 s holds |
| Non-robotic | stroke groups 4 / 4 / 4 / 3 at ×1.00 / 0.88 / 1.05 / 0.92 |
| Clipboard mostly stable | ±0.65° press reaction only |
| Breathing, 2–3 px rise | 2.5 px lift + chest scale, 2 breaths per loop |
| Slight weight shift | ±1.8 px |
| Head ≤ 2–3°, nods, bob | ±2.1°, two nods inside the pauses |
| Ears/hair delayed | ±2.1–2.3°, 85 ms / 65 ms lag |
| Tail slow small arc | ±2.8° base, ±6.3° tip, 2 swishes per loop |
| Stethoscope subtle | ±0.5° |
| Wink preserved, only open eye animates | yes |
| One quick blink | 9 frames of movement, at 3.62 s inside the second pause |
| Artwork/colour/proportion preserved | yes — pixels never edited |

Feet and their contact shadow are pinned by a static `ground` bone.

## Known limitation — the blink

Carried over from `Idle_Wave`, same cause: **the blink is a fast partial close
(~42%), not a full lid close.** The rigid monocle ring sits only ~21 px from the
eye's edge while a full close needs ~35 px of travel, so anything deeper
visibly ovalises the ring. Verified again on this pose — the ring stays rigid at
the shipped depth. The fix is the same: supply the eye and eyelid as separate
layers, or a 2-frame eye sprite.

Also inherent to deforming one flat image: the pen and paw sit on top of the
clipboard, and the stethoscope on top of the coat, so those parts share pixels
with what's behind them. Their motion is deliberately small for that reason.

## Integration

No state machine; play the timeline directly.

```swift
RiveViewModel(fileName: "DrVix_Idle_Write", animationName: "Idle_Write").view()
```
```kotlin
RiveAnimationView(context).apply { setRiveResource(R.raw.drvix_idle_write, animationName = "Idle_Write") }
```
```dart
RiveAnimation.asset('assets/DrVix_Idle_Write.riv', animations: ['Idle_Write'])
```

`Idle_Write` loops on its own (`loopValue = 1`) — don't wrap it in a one-shot
controller.

The `.riv` files are **not yet added to the Xcode project**; that project-file
change is left for you.

## Rebuilding

```bash
npm install @rive-app/canvas-advanced @rive-app/webgl2-advanced
python3 prep.py vix-writing.png vixw_crop.png alpha.raw metaw.json 1.0
ASSET=vixw_crop.png META=metaw.json RIG=./rig_write OUT=DrVix_Idle_Write.riv node build.js
node validate.js DrVix_Idle_Write.riv && RIG=./rig_write node analyze.js
```

Tuning lives in `rig_write.js`: `LANDMARKS` (pivots), `STROKES` / `linePos` /
`penLift` (the writing rhythm), `NODS`, `BLINK_AT`, and the period constants.
Keep every period a divisor of 5 s or the loop seam opens up — `analyze.js`
reports it.
