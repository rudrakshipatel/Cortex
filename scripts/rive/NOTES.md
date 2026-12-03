# Dr Vix `Idle_Wave` — build notes

## What shipped

`Cortex/Animations/DrVix_Idle_Wave.riv` — 1.20 MB (texture 1.01 MB + rig 166 KB)
`Cortex/Animations/DrVix_Idle_Wave_lite.riv` — 492 KB (same rig, 62% texture)

Artboard `DrVix` 1024×1024 · one timeline `Idle_Wave` · 60 fps · 300 frames
(5.000 s) · `loop = 1` · transparent · no state machine.

## Approach, and why

The source art is a single flat raster. Cutting it into 14 sprite layers would
have required inpainting everything hidden behind the arm, head and tail —
i.e. redrawing artwork the brief says not to touch.

So the sprite is imported **whole and unmodified** and deformed by a skinned
mesh instead:

- one `Image` (the original PNG, losslessly cropped to its content box only)
- a **non-uniform structured mesh**: 2,343 vertices / 4,412 triangles, dense
  over the eye and arm, coarse over the coat. Quads that cover only empty
  space are dropped (2,206 of 3,120 kept).
- **15 bones**, each with a smooth influence region (capsule / disc / ellipse,
  with an optional rigid `core` so solid parts like the paw rotate as a unit).

Bones are flat `RootBone`s rather than a tip-to-tip chain. Rive parents a child
bone at its parent's tip, which would have forced anatomically wrong pivots
(both ears would have to originate from one point). Instead each bone sits
where it belongs and the **hierarchy is composed analytically and baked** —
`rig.js` declares a motion parent per bone and `worldDeltas()` multiplies the
chain, so the paw genuinely inherits shoulder → elbow → wrist.

Keyframes are baked then reduced greedily: keys are inserted at the
worst-reconstructed frame until every frame is within tolerance (0.03 px /
0.03°), and each segment picks whichever interpolator fits better (linear or
cubic ease-in-out). 3,584 keyframes across 63 animated properties.

## Spec compliance

| Requirement | Result |
| --- | --- |
| Transparent background | yes — source alpha untouched |
| Seamless loop | frame 0 vs 300 differ by **0.00e+0 px** |
| 4–6 s, 60 fps | 5.000 s, 60 fps, 300 frames |
| ~3 gentle waves | 3 cycles, per-cycle amplitude 1.0 / 0.86 / 0.97 |
| Wave from shoulder, not rigid | shoulder ±6.5°, elbow ±10.5°, wrist ±12.5°, each lagging the last by 55 ms |
| Paw tilts during wave | extra 2nd-harmonic tilt on the wrist |
| Torso shifts a few px | ±3.0 px horizontal |
| Breathing, 2–3 px up | 2.5 px lift + chest scale, 2 breaths per loop |
| Head ≤ ±3° + bob | ±2.75°, 1.2 px bob on the breath |
| Ears delayed, never floppy | ±2.5–2.9°, 85 ms lag |
| Hair follow-through | 65 ms lag |
| Tail slow small arc | ±3.2° base / ±7.1° tip, 2 swishes per loop |
| Stethoscope subtle swing | ±0.75°, 7.6 px, 160 ms lag |
| Wink preserved, only open eye animates | yes — no change to the winked eye |
| Artwork/colour/proportion preserved | yes — pixels never edited |

Feet and their contact shadow are pinned by a static `ground` bone, so the
sway reads as a weight shift rather than the whole character sliding.

## Known limitation — the blink

**The blink is a fast partial close (~42%), not a full lid close.**

The open eye sits inside a rigid monocle whose inner ring is only ~21 px from
the eye's edge, while a full close needs ~35 px of travel. Any deformation
large enough to shut the eye visibly drags and ovalises the monocle ring —
tested, and it reads as a glitch. The shipped blink is tuned to stay clean:
sharp falloff (`pow: 3`) confined to an eye-shaped region, ring untouched.

To get a true blink, the art needs one of:

1. the eye and an eyelid supplied as **separate layers** (then the lid becomes
   a real shape that closes behind the monocle glass), or
2. a small **2-frame eye sprite** (open / closed) swapped on the blink.

Either is a small change to `rig.js` + `build.js` once the art exists.

Two other things worth knowing, both inherent to deforming one flat image:
the stethoscope and the monocle share pixels with the coat and face behind
them, so their motion is deliberately kept tiny (≤ 8 px) — larger movement
would smear what is drawn underneath.

## Integration

The file has no state machine; play the timeline directly.

**iOS** — add the `.riv` to the app target, then:

```swift
RiveViewModel(fileName: "DrVix_Idle_Wave", animationName: "Idle_Wave").view()
```

**Android** — put it in `res/raw/`:

```kotlin
RiveAnimationView(context).apply { setRiveResource(R.raw.drvix_idle_wave, animationName = "Idle_Wave") }
```

**Flutter** — declare under `assets:` in `pubspec.yaml`:

```dart
RiveAnimation.asset('assets/DrVix_Idle_Wave.riv', animations: ['Idle_Wave'])
```

`Idle_Wave` already loops on its own (`loopValue = 1`); don't wrap it in a
one-shot controller.

The `.riv` files are **not yet added to the Xcode project** — they were copied
into `Cortex/Animations/` but adding them to the target is a project-file
change I left for you.
