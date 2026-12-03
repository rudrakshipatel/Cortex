# Dr Vix `Happy_Tail_Wag` — build notes

## What shipped

`Cortex/Animations/DrVix_Happy_Tail_Wag.riv` — 1.29 MB (texture 1.08 MB + rig 205 KB)
`Cortex/Animations/DrVix_Happy_Tail_Wag_lite.riv` — 686 KB (same rig, 62% texture)

Artboard `DrVix` 1254×1254 · one timeline `Happy_Tail_Wag` · 60 fps · 300 frames
(5.000 s) · `loop = 1` · transparent · no state machine.

Source art: `scripts/rive/vix-tailwag.png`, from the black-background original via
`extract_black.py` (`MARK_MIN=200 MARK_SAT=15` keeps the three painted sparkle
stars by the lens).

## The tail — the focus

Three segments, `tail1` (base) → `tail2` (mid) → `tail3` (tip), each a child of
the last, so the tip inherits the base and adds its own swing. Each segment is
driven by the same wag signal at an increasing **time lag** (base 0, mid 55 ms,
tip 115 ms), which makes the tip whip softly behind the base — real
follow-through, not a rigid swing. The mesh over the tail is dense, so the fur
bends and reshapes through the swing rather than rotating stiffly.

The wag signal itself is built to look natural and still loop perfectly:

```
wag(t) = amplitude(u) · sin(phase(u))          u = t / 5
phase(u) = 2π·6·u − 6·0.55·sin(2π·u)   // 6 cycles, but faster mid-loop, easing at the ends
amplitude(u) = 0.5 + 0.5·(0.5 − 0.5cos(2π·u)) // gentle at the ends, full in the middle
```

Because `sin(phase)`, `amplitude`, and the phase *speed* all match at `t=0` and
`t=5`, the loop is seamless in value **and** velocity — no visible hitch. The
amplitude envelope gives the brief's "gentle → swell → hold → ease → return",
and the phase's speed variation gives "wagging speed varies naturally."

Measured world rotations: **base ±17.9°, mid ±24.8°, tip ±29.6°** — essentially
the requested ±18 / ±24 / ±30.

## Everything else

- **Body** sways −1.6° opposite the tail; breathing 2% chest / 2.5 px, 2 per loop.
- **Head** ±2.0° (a −0.5° local sway composed with the torso), synced to the body.
- **Ears / hair** lag the head 90 / 70 ms; **stethoscope** lags the sway, damped.
- **Magnifying glass** gives a tiny delayed wrist sway, rotated **about the lens
  centre** so the "?" holds perfectly still.
- **Sparkle**: two small `Star` shapes near the lens fade **in and out** once per
  loop (a "twinkle" mode added to `sparkles.js` — a slow symmetric envelope
  rather than the snappy pop used by the clap). White/pale-blue to match the
  painted sparkles, which are also preserved in the art.
- **Blink**: one quick partial blink of the open eye at 3.2 s (right eye winks,
  untouched).

## Spec compliance

| Requirement | Measured |
| --- | --- |
| 4–6 s, 60 fps | 5.000 s, 300 frames |
| Seamless loop | bones **0.00e+0 px**, sparkles **0.00e+0** |
| Tail base / mid / tip ≈ ±18 / 24 / 30° | ±17.9 / 24.8 / 29.6° |
| Wag from the base, delayed follow-through, tip lags | base→mid→tip lags 0 / 55 / 115 ms |
| Amplitude swells then eases; speed varies | amplitude + phase-speed envelopes |
| Soft & fluffy, not rigid | dense tail mesh deforms through the swing |
| Torso 1–2° opposite the tail | −1.6° |
| Breathing 2% / 2–3 px | 2% chest, 2.5 px |
| Head ≤ ±2°, synced | ±2.0° |
| Magnifying glass tiny delayed sway, ? still | glass ±1.9° about the lens centre; ? holds |
| Sparkle near lens fades in/out once | 2 Star twinkles, symmetric fade |
| Ears delayed, never floppy; hair follow-through | 90 / 70 ms lag, small |
| Stethoscope delayed, damped | ±2°, lagged |
| Wink preserved, only open eye blinks | yes |
| Original art preserved | pixels never edited; painted sparkles kept |

## Known limitation — the blink

Same as the other poses: partial close (~42%) because the monocle ring is close
to the open eye. See `NOTES.md`.

## Integration

No state machine; play the timeline directly.

```swift
RiveViewModel(fileName: "DrVix_Happy_Tail_Wag", animationName: "Happy_Tail_Wag").view()
```
```kotlin
RiveAnimationView(context).apply { setRiveResource(R.raw.drvix_happy_tail_wag, animationName = "Happy_Tail_Wag") }
```
```dart
RiveAnimation.asset('assets/DrVix_Happy_Tail_Wag.riv', animations: ['Happy_Tail_Wag'])
```

Loops on its own (`loopValue = 1`).

## Rebuilding

```bash
npm install @rive-app/canvas-advanced @rive-app/webgl2-advanced
MARK_MIN=200 MARK_SAT=15 python3 extract_black.py "~/Downloads/Dr. Vix poses/ChatGPT Image Jun 23, 2026, 10_49_31 PM.png" vix-tailwag.png
python3 prep.py vix-tailwag.png vixw2_crop.png alpha.raw metaw2.json 1.0
ASSET=vixw2_crop.png META=metaw2.json RIG=./rig_tailwag OUT=DrVix_Happy_Tail_Wag.riv node build.js
node validate.js DrVix_Happy_Tail_Wag.riv && RIG=./rig_tailwag node analyze.js
```

Tail feel lives in `rig_tailwag.js`: `WAG_N` (cycles), `SPEED_VARY`, `AMP_MIN`,
the per-segment amplitudes and lags. The lens twinkle is the `sparkles.build(...)`
call at the bottom.
