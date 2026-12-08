# Sound credits

All 8 in-app feedback sounds (`Cortex/Sounds/fb_*.caf`) are **original**.
They are synthesised from plain sine tones by `Tools/sounds/generate_feedback_sounds.py`
(Python standard library + the built-in macOS `afconvert`). No recordings, samples,
sound packs or other third-party audio are used.

- Author: generated for Curion (2026-12-08)
- Licence: **Creative Commons Zero (CC0 1.0), public-domain dedication**
  https://creativecommons.org/publicdomain/zero/1.0/
- No attribution is required, nothing was downloaded or purchased.

Format: mono, 44.1 kHz, 16-bit little-endian PCM in a `.caf` file (plays as an iOS system sound).

| App file (Cortex/Sounds/) | Event | Sound | Peak | Length |
|---|---|---|---|---|
| fb_button.caf       | buttonTapped           | soft tap, 610 → 520 Hz glide | −28 dBFS | 0.12 s |
| fb_tab.caf          | tabChanged             | very soft tick, 700 Hz        | −31 dBFS | 0.10 s |
| fb_toggle_on.caf    | toggleChanged (on)     | two notes up, D5 → G5         | −28 dBFS | 0.20 s |
| fb_toggle_off.caf   | toggleChanged (off)    | two notes down, G5 → D5       | −30 dBFS | 0.20 s |
| fb_correct.caf      | correctAnswer          | gentle rising fifth, D5 → A5  | −19 dBFS | 0.62 s |
| fb_wrong.caf        | wrongAnswer            | soft falling third, G4 → E4   | −21 dBFS | 0.50 s |
| fb_subscription.caf | subscriptionPurchased  | warm C-E-G chime + soft C6    | −19 dBFS | 1.05 s |
| fb_credits.caf      | creditsPurchased       | short A-C#-E chime            | −20 dBFS | 0.55 s |

## Changing a sound

1. Edit the matching function in `Tools/sounds/generate_feedback_sounds.py`.
2. Run it from the repo root (it overwrites `Cortex/Sounds/fb_*.caf`):
   ```
   python3 -I Tools/sounds/generate_feedback_sounds.py
   ```
3. Update the table above.

To use a different (e.g. downloaded) sound instead, convert it to `.caf` (under 30 s; keep UI
sounds under about 0.5 s), overwrite the file or change its name in `FeedbackEvent.soundFile`
(`Shared/Feedback/FeedbackManager.swift`), and record its source and exact licence here.

If a file is missing, the app stays silent for that event and doesn't crash.
