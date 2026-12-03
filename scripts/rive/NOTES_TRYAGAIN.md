# Dr Vix `Try_Again` — build notes

## What shipped

`Cortex/Animations/DrVix_Try_Again.riv` — 1.25 MB (texture 1.02 MB + rig 229 KB)
`Cortex/Animations/DrVix_Try_Again_lite.riv` — 690 KB (same rig, 62% texture)

Artboard `DrVix` 1254×1254 · one timeline `Try_Again` · 60 fps · 300 frames
(5.000 s) · `loop = 1` · transparent · no state machine.

Source art: `scripts/rive/vix-tryagain.png`, from the black-background original
in `~/Downloads/Dr. Vix poses/`, via `extract_black.py`.

## Source prep

Black background, same extractor as the thumbs-up pose. The difference here: the
three grey-blue **"hmm" thought squiggles** by the ear are low-saturation, so
the default colour filter dropped them. The extractor's keep-thresholds are now
env-tunable — this pose runs with `MARK_MIN=450 MARK_SAT=15` to keep them (they
come out as three arcs at ~sat 25, sizes 491/688/1680 px). The contact shadow is
recovered as semi-transparent black as before.

## Two things unique to this pose

1. **Both eyes blink.** The other four poses wink, so only the open eye moves.
   This character is sad with both eyes open, so there are two blink bones. The
   left eye sits inside the monocle ring (tight, high-gain, sharp-tailed, closes
   ~44% to keep the ring rigid); the right eye has no ring, so it closes ~72%
   for a proper thoughtful blink. It's a **slow** blink (0.14 s close / 0.05 s
   hold / 0.20 s open — 22 frames of movement) so it reads as pensive, not
   sleepy.

2. **The "?" stays still while the glass searches.** The magnifying glass's
   inspection motion is a rotation **about the lens centre** — which is exactly
   where the ? sits — so the rim and handle sweep while the ? barely moves.
   Verified frame-by-frame. The glass is a rigid unit (core plateau, no shear).

## Approach & emotion

Same skinned-mesh technique as the other four poses (see `NOTES.md`). 3,412
vertices / 7,198 triangles, **17 bones**, 3,111 keyframes. Everything is
deliberately **slower and smaller** than the success poses — one long breath and
one slow tail sway per loop (period 5 s, not 2.5 s), and the tail quiets further
during the search.

Sequence, driven by a `sigh` posture envelope plus windowed `search` and
`shake` (smoothstep knots => seamless, zero-velocity seam):

- **0.00–0.75 s** idle, gentle breath, glass steady
- **0.75–1.55 s** the sigh: head lowers (+7 px, −1° tilt), ears tilt back ~1.7°,
  shoulders settle, glass lowers with the arm, torso leans forward 2°
- **1.55–3.10 s** slow left-right inspection through the glass (~1.5 sweeps),
  tail movement drops to 40%
- **3.15–4.30 s** one tiny "not quite" head shake, ±3° local
- **4.30–5.00 s** ease back to the base pose

## Spec compliance

| Requirement | Measured |
| --- | --- |
| 4–6 s, 60 fps | 5.000 s, 300 frames |
| Seamless loop | bones **0.00e+0 px** |
| Slower than the success poses | one breath + one tail sway per loop (½ the rate) |
| Head lowers + sigh, ears back, shoulders drop, glass lowers, lean 2° | head +7 px / −1°, ears 1.7° back, torso +2° |
| Slow left-right inspection, subtle | head yaw ±1.3°, glass ±2.6° about the lens |
| One tiny head shake, ~3° L then R, return | ±3° local head shake, 3.15–4.30 s |
| Head max ~4° | world head rotation within ±3.7° |
| Magnifying glass alive, small wrist rotations, ? still | glass rotates about the ? centre; ? holds still |
| Reduced tail, slow gentle sway | ±1.8° base, ×0.4 during the search |
| Ears back + delayed recovery, never floppy | 1.7° back + 95 ms lag |
| Stethoscope delayed, damped | ±2.1°, lagged off breath/sigh |
| Both eyes slow thoughtful blink | 22-frame blink at 2.35 s, L 44% / R 72% |
| Sad expression preserved, art unaltered | pixels never edited; ? and squiggles kept |
| Warm/encouraging, not defeated | small amplitudes, gentle easing throughout |

## Known limitation — the blink depth

As with the other poses, the **left** eye's close is partial (44%) because the
rigid monocle ring is close by. Here the right eye compensates (72%), so the
blink still reads clearly. A fuller symmetric blink would need the eye and eyelid
as separate layers, or a 2-frame eye sprite. See `NOTES.md`.

## Integration

No state machine; play the timeline directly.

```swift
RiveViewModel(fileName: "DrVix_Try_Again", animationName: "Try_Again").view()
```
```kotlin
RiveAnimationView(context).apply { setRiveResource(R.raw.drvix_try_again, animationName = "Try_Again") }
```
```dart
RiveAnimation.asset('assets/DrVix_Try_Again.riv', animations: ['Try_Again'])
```

Loops on its own (`loopValue = 1`).

## Rebuilding

```bash
npm install @rive-app/canvas-advanced @rive-app/webgl2-advanced
MARK_MIN=450 MARK_SAT=15 python3 extract_black.py "~/Downloads/Dr. Vix poses/ChatGPT Image Jun 24, 2026, 12_05_14 AM.png" vix-tryagain.png
python3 prep.py vix-tryagain.png vixa_crop.png alpha.raw metaa.json 1.0
ASSET=vixa_crop.png META=metaa.json RIG=./rig_tryagain OUT=DrVix_Try_Again.riv node build.js
node validate.js DrVix_Try_Again.riv && RIG=./rig_tryagain node analyze.js
```

Timing lives in `rig_tryagain.js`: the `sigh` knots, `search`, `shake`,
`BLINK_AT`, and the (deliberately slow) period constants.
