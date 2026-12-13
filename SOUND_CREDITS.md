# Sound credits

Curion's in-app feedback sounds were generated with **ElevenLabs Sound Effects**
(model `eleven_text_to_sound_v2`) on a paid ElevenLabs plan (Creator), which
includes commercial use. They were picked by the Curion team on 2026-12-13 from a
set of candidates, then trimmed, faded and levelled for UI use.

Same audio in both apps:
- iOS: `Cortex/Sounds/*.caf` (mono, 44.1 kHz, 16-bit PCM; plays as an iOS system sound)
- Android (Flutter app): `android/app/src/main/res/raw/*.wav` (same format)

| File | Event | Sound | Peak | Length |
|---|---|---|---|---|
| fb_button       | buttonTapped                  | tiny glass tick        | −15 dBFS | 0.06 s |
| fb_tab          | tabChanged                    | soft synth tick        | −18 dBFS | 0.25 s |
| fb_toggle       | toggleChanged (on AND off)    | bubbly pop             | −15 dBFS | 0.22 s |
| fb_credits      | creditsPurchased              | glass chime + coin     | −9 dBFS  | 0.82 s |
| fb_subscription | subscriptionPurchased         | bubbly pops + chime    | −8 dBFS  | 1.21 s |

Answers:
- **Wrong answer:** no sound, by design.
- **Correct answer:** no sound yet (new chime still to be chosen). When it is added
  as `fb_correct`, it plays only for a finished case scored **above 70**
  (`Feedback.correctSoundAbove` / `CurionFeedback.correctSoundAbove`).

Haptics (Vibration mode) are unchanged.

The old sine-tone generator (`Tools/sounds/generate_feedback_sounds.py`) is retired;
don't run it, it would overwrite these files.
