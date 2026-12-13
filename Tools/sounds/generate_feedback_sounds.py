#!/usr/bin/env python3
"""Generate Curion's UI feedback sounds (Cortex/Sounds/fb_*.caf).

RETIRED (2026-12-13): the app now ships ElevenLabs sounds picked by the team
(see SOUND_CREDITS.md). Do NOT run this: it would overwrite them with the old
sine-tone set. Kept only for reference.

Every sound here is ORIGINAL: synthesised from plain sine tones by this script.
No recordings or third-party audio are used, so there is no external licence.
The sounds are dedicated to the public domain (CC0 1.0).

Design rules (from the product brief):
  * soft, warm, never sharp or piercing: pure sine tones with a tiny 2nd
    partial, a gentle rounded attack (no click) and a smooth exponential decay
  * mid register only (≈330–1050 Hz), nothing shrill
  * short and quiet: taps peak around -28 dBFS, results around -19 dBFS
  * professional, not arcade-like: simple intervals, no buzzes or fanfares

Run from the repo root:   python3 Tools/sounds/generate_feedback_sounds.py
Needs only the Python standard library + macOS `afconvert` (built in).
"""
import math
import os
import struct
import subprocess
import sys
import tempfile
import wave

RATE = 44_100
OUT_DIR = os.path.join(os.path.dirname(__file__), "..", "..", "Cortex", "Sounds")


def note(buf, freq, start, dur, tau, amp=1.0, attack=0.006, glide_to=None,
         partials=((1, 1.0), (2, 0.10))):
    """Add one soft tone into `buf` (a list of floats)."""
    n0 = int(start * RATE)
    n = int(dur * RATE)
    need = n0 + n
    if len(buf) < need:
        buf.extend([0.0] * (need - len(buf)))
    phase = [0.0] * len(partials)
    for i in range(n):
        t = i / RATE
        f = freq if glide_to is None else freq + (glide_to - freq) * min(1.0, t / max(dur * 0.6, 1e-3))
        # rounded attack (raised cosine) → no click; exponential decay → no hard stop
        a = 0.5 - 0.5 * math.cos(math.pi * min(1.0, t / attack))
        env = a * math.exp(-t / tau)
        s = 0.0
        for k, (mult, gain) in enumerate(partials):
            phase[k] += 2 * math.pi * f * mult / RATE
            s += gain * math.sin(phase[k])
        buf[n0 + i] += amp * env * s


def finish(buf, peak_db, tail=0.03):
    """Soft room tail, fade the last few ms to silence, normalise to `peak_db`."""
    buf.extend([0.0] * int(tail * RATE))
    for delay, gain in ((0.031, 0.10), (0.057, 0.05)):   # two faint early reflections
        d = int(delay * RATE)
        src = buf[:]
        for i in range(d, len(buf)):
            buf[i] += gain * src[i - d]
    fade = int(0.012 * RATE)
    for i in range(fade):
        buf[-1 - i] *= i / fade
    peak = max(abs(x) for x in buf) or 1.0
    target = 10 ** (peak_db / 20)
    return [x / peak * target for x in buf]


def write_caf(name, samples):
    os.makedirs(OUT_DIR, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        wav_path = os.path.join(tmp, name + ".wav")
        with wave.open(wav_path, "wb") as w:
            w.setnchannels(1)
            w.setsampwidth(2)
            w.setframerate(RATE)
            w.writeframes(b"".join(struct.pack("<h", int(max(-1, min(1, s)) * 32767)) for s in samples))
        out = os.path.abspath(os.path.join(OUT_DIR, name + ".caf"))
        subprocess.run(["afconvert", "-f", "caff", "-d", "LEI16@44100", wav_path, out], check=True)
    print(f"  {name}.caf  {len(samples) / RATE * 1000:.0f} ms")


def sounds():
    s = {}

    # General button: a tiny, low "tok" — felt more than heard.
    b = []
    note(b, 610, 0, 0.09, tau=0.026, glide_to=520, partials=((1, 1.0), (2, 0.06)))
    s["fb_button"] = finish(b, -28)

    # Tab switch: even softer and shorter than a button.
    b = []
    note(b, 700, 0, 0.07, tau=0.020, partials=((1, 1.0),))
    s["fb_tab"] = finish(b, -31)

    # Toggle on: two quick notes stepping UP (D5 → G5).
    b = []
    note(b, 587.33, 0.000, 0.10, tau=0.030)
    note(b, 783.99, 0.045, 0.12, tau=0.035)
    s["fb_toggle_on"] = finish(b, -28)

    # Toggle off: the same two notes stepping DOWN, a touch quieter.
    b = []
    note(b, 783.99, 0.000, 0.10, tau=0.030)
    note(b, 587.33, 0.045, 0.12, tau=0.035)
    s["fb_toggle_off"] = finish(b, -30)

    # Correct answer: a warm rising fifth (D5 → A5), like a soft mallet.
    b = []
    note(b, 587.33, 0.000, 0.45, tau=0.16, attack=0.005)
    note(b, 880.00, 0.085, 0.50, tau=0.20, attack=0.005)
    s["fb_correct"] = finish(b, -19)

    # Wrong answer: a gentle, low falling third (G4 → E4). Calm, not an alarm.
    b = []
    note(b, 392.00, 0.000, 0.30, tau=0.12, attack=0.012, partials=((1, 1.0), (2, 0.05)))
    note(b, 329.63, 0.110, 0.36, tau=0.15, attack=0.012, partials=((1, 1.0), (2, 0.05)))
    s["fb_wrong"] = finish(b, -21)

    # Subscription confirmed: an unhurried C-major arpeggio with a soft top note.
    b = []
    for i, f in enumerate((523.25, 659.25, 783.99)):
        note(b, f, i * 0.09, 0.60, tau=0.24, attack=0.006)
    note(b, 1046.50, 0.27, 0.75, tau=0.30, amp=0.45, attack=0.008, partials=((1, 1.0),))
    s["fb_subscription"] = finish(b, -19)

    # Credits added: a quick, light A-major triad — shorter than the subscription.
    b = []
    for i, f in enumerate((440.00, 554.37, 659.25)):
        note(b, f, i * 0.06, 0.40, tau=0.16, attack=0.005)
    s["fb_credits"] = finish(b, -20)
    return s


if __name__ == "__main__":
    if sys.platform != "darwin":
        sys.exit("Needs macOS (uses afconvert).")
    print("Writing", os.path.abspath(OUT_DIR))
    for name, samples in sounds().items():
        write_caf(name, samples)
