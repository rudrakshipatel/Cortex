# Dr Vix `Success_Clap` — build notes

## What shipped

`Cortex/Animations/DrVix_Success_Clap.riv` — 1.14 MB (texture 933 KB + rig 203 KB)
`Cortex/Animations/DrVix_Success_Clap_lite.riv` — 625 KB (same rig, 62% texture)

Artboard `DrVix` 1254×1254 · one timeline `Success_Clap` · 60 fps · 300 frames
(5.000 s) · `loop = 1` · transparent · no state machine.

Source art: `scripts/rive/vix-clap.png`, from the black-background original via
`extract_black.py` (`MARK_MIN=500 MARK_SAT=60` keeps the seven painted star /
burst pieces).

## The clap — how it's honest about a flat raster

The paws are drawn pressed palm-to-palm. You can't cleanly split two paws that
overlap in a flat image without repainting, so the clap is authored as an
**open-then-close about the wrist hinge**: the clasped hands are one rigid unit
pivoted at the heel of the palms; between beats the arm draws them up-and-back
and the hands rotate open ~7.5° (fingertips part), and each beat returns them
**exactly to the drawn contact pose** — never past it, so they never
interpenetrate. The "compression / overshoot" the brief asks for at contact is a
brief **squash + rebound** of the hands (scaleX −10%), not extra travel.

Four gentle claps. `clapDraw(t)` is a cosine that sits at 0 (hands together) with
zero velocity at both window ends, so it joins the idle seamlessly; contacts fall
at **t = 1.5, 2.5, 3.5, 4.5 s**. Every impact effect (body bounce, head nod, hand
squash, star pulse, sparkle pop) is a short bump keyed off those same contacts.

## Vector sparkles

The brief asked for lightweight vector sparkles. These are real Rive **`Star`**
parametric paths (points 4–5, inner radius, corner radius) — a core type added to
the serializer for this pose — filled with warm golds sampled to match the
painted stars. 13 sparkles pop (scale up + fade + small outward drift) near the
paws across the four claps, staggered. Each is a pure function of time and
finishes (scale + opacity back to 0) before the loop closes — their lifetimes are
clamped so the last clap's sparkles don't bleed past t=5.0 and pop at the seam.

The painted star burst in the artwork is also kept and given a gentle scale pulse
on each clap (a bone over that region, ×1.16 at the peak).

## Spec compliance

| Requirement | Measured |
| --- | --- |
| 4–6 s, 60 fps | 5.000 s, 300 frames |
| Seamless loop | bones **0.00e+0 px**, sparkles **0.00e+0** |
| 3–4 gentle claps | 4 claps at 1.5 / 2.5 / 3.5 / 4.5 s |
| From the shoulders, elbows bend, wrists rotate | arm draws ±4.6°, hands open ±7.5° about the wrist hinge |
| Anticipation / contact / compression / separation / recovery | open→contact→squash(−10%)+rebound→open |
| Tiny overshoot + rebound, soft easing | squash + rebound at each contact |
| No pass-through, clean readable contact | hands never rotate past the drawn contact pose |
| Breathing, chest ~2%, 2–3 px rise | 2.0% scale, 2.2 px, 2 breaths per loop |
| Tiny upward body bounce per clap | 4 px damped bump at each contact |
| Head reacts, small bounce + nod, ≤3° | ±1.4°, +bob on each clap |
| Ears delayed follow-through, never floppy | 90 ms lag, small |
| Hair follow-through | 70 ms lag |
| Slow happy tail wag, bigger during applause | idle ±3.2° tip, boosted during the claps |
| Stethoscope delayed, damped | ±2.2°, lagged off bounce/breath |
| Wink preserved, only open eye animates | yes (right eye winks, untouched) |
| One natural blink | at 2.05 s |
| Sparkles: scale up + fade near the paws, vector shapes | 13 Star shapes, staggered pops |
| Original art preserved | pixels never edited; painted stars kept + pulsed |

## Known limitation — the blink

Same as the other poses: the open eye's blink is a partial close (~42%) because
the monocle ring is close by. See `NOTES.md`.

## Integration

No state machine; play the timeline directly.

```swift
RiveViewModel(fileName: "DrVix_Success_Clap", animationName: "Success_Clap").view()
```
```kotlin
RiveAnimationView(context).apply { setRiveResource(R.raw.drvix_success_clap, animationName = "Success_Clap") }
```
```dart
RiveAnimation.asset('assets/DrVix_Success_Clap.riv', animations: ['Success_Clap'])
```

Loops on its own (`loopValue = 1`).

## Rebuilding

```bash
npm install @rive-app/canvas-advanced @rive-app/webgl2-advanced
MARK_MIN=500 MARK_SAT=60 python3 extract_black.py "~/Downloads/Dr. Vix poses/ChatGPT Image Jun 24, 2026, 12_18_20 PM.png" vix-clap.png
python3 prep.py vix-clap.png vixk_crop.png alpha.raw metak.json 1.0
ASSET=vixk_crop.png META=metak.json RIG=./rig_clap OUT=DrVix_Success_Clap.riv node build.js
node validate.js DrVix_Success_Clap.riv && RIG=./rig_clap node analyze.js
```

Character timing lives in `rig_clap.js` (`CONTACTS`, `clapDraw`, `bounce`,
`compress`, `starPop`, `BLINK_AT`). The sparkles live in `sparkles.js`
(`build(origin, contacts, perClap)`, colours, size/life ranges).
