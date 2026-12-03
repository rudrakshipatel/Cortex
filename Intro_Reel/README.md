# Intro_Reel — Cortex first introduction video

## Deliverables

| File | What it is |
|---|---|
| `Cortex_Intro_Reel_1080x1920.mp4` | **Final video**, ready to publish (Reels / TikTok / Shorts) |
| `Cortex_Intro_Reel_poster.jpg` | Thumbnail/cover frame (also baked in as frame 0 of the MP4) |
| `STORYBOARD.md` | Scene-by-scene breakdown, creative rationale, accuracy notes |
| `share-copy.txt` | Caption, ready to post |
| `src/` | Editable Remotion (React) source for the whole video |
| `tools/make-audio.mjs` | Soundtrack and SFX generator (original, synthesised) |
| `public/app/` | Real Cortex screen-recording subclips used in the edit |
| `public/rive/` | Dr. Vix (doctor) Rive animations, copied from `Cortex/Animations` |
| `public/brand/` | App icon and Cortex mark (copied from `Shared/Assets.xcassets`) |
| `public/audio/` | `mix.wav` (final), plus separate `music-stem.wav` and `sfx-stem.wav` |
| `assets/recordings/` | Full simulator sessions the clips were cut from (30 fps). Put the iPhone voice recording here too. |

## Export details

- **Duration:** 45.0 s (1350 frames)
- **Resolution:** 1080 × 1920 (9:16)
- **Frame rate:** 30 fps, constant
- **Video:** H.264 High, yuv420p, fast-start
- **Audio:** AAC 320 kbps, 48 kHz stereo, −14 LUFS integrated, −1 dBTP
- **Safe areas:** all readable text sits between y = 250 and 1536 and clear of the right 140 px of the lower half (the platform UI zones)

## Making changes

```bash
cd Intro_Reel
npm install                 # once
npm run studio              # live preview + scrubbing in the browser
```

- **Copy** (hook, taglines, CTA, URL): the `COPY` object at the top of `src/CortexIntro.tsx`.
- **Scene timing:** `src/timeline.json`, which both the video and the soundtrack read. If you move a scene, run `npm run music` so the hits follow it.
- **Which clip plays when, and the camera zooms:** the `shots`, `cams`, `taps` and `marks` arrays in the `Demo` component.
- **Colours and fonts:** `src/components/kit.tsx` (`C` palette; Manrope + Nunito from Google Fonts).

Render:

```bash
npm run music     # regenerate public/audio/mix.wav from timeline.json
npm run render    # → out/cortex-intro-raw.mp4
```

Finish (poster as frame 0, −14 LUFS): `POSTER_FRAME=1200 npm run finish`.

### The voice-mode recording

Already in: `assets/recordings/voice-mode-iphone.mov` was cut to `public/app/voice.mp4` + `public/audio/voice.wav` (0.2–2.4 s and 3.15–7.95 s of the recording). To swap in a different take:

1. Record on iPhone: Control Centre → Screen Recording, long-press → **Microphone On**. In a simulator case, tap the mic, ask 1–2 questions out loud, and let the patient answer.
2. Copy the file into `assets/recordings/`, then run `bash tools/prep-voice.sh assets/recordings/<file> <start_s> 5`. Choose the start so the 5 s window covers your question and the patient's spoken answer.
3. In `src/CortexIntro.tsx` set `VOICE.hasFootage = true`. In `src/timeline.json` set `"voiceDuck": [17, 22]`.
4. Run `npm run music && npm run render && POSTER_FRAME=1200 npm run finish`.

`remotion.config.ts` points at the Chrome headless shell already installed under `~/Downloads/videos`. Delete that line to let Remotion download its own.
