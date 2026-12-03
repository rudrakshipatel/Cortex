// Cortex intro reel — original soundtrack + sound design, synthesised from scratch.
// No samples, no third-party audio: everything below is generated, so the
// result is fully owned and royalty-free.
//
//   node tools/make-audio.mjs        → public/audio/music.wav, sfx.wav, mix.wav
//
// Everything sits on one grid: 120 BPM, counted from frame 0 (beat = 0.5 s =
// 15 frames at 30 fps). Cue times come from src/timeline.json, the same file
// the video reads, so sound and picture can't drift apart.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const TL = JSON.parse(fs.readFileSync(path.join(ROOT, "src/timeline.json"), "utf8"));
const SR = 48000;
const DUR = TL.durationSec + 0.0;
const N = Math.round(SR * DUR);
const BEAT = 60 / TL.bpm;
const BAR = BEAT * 4;
const sec = (s) => Math.round(s * SR);

// ---------- helpers ----------
let seed = 1234567;
const rnd = () => { seed = (seed * 1664525 + 1013904223) >>> 0; return seed / 4294967296; };
const noise = () => rnd() * 2 - 1;
const mtof = (m) => 440 * Math.pow(2, (m - 69) / 12);
const clamp = (x, a, b) => Math.max(a, Math.min(b, x));
const smooth = (x) => { x = clamp(x, 0, 1); return x * x * (3 - 2 * x); };
const buf = () => [new Float32Array(N), new Float32Array(N)];
const add = (b, i, l, r = l) => { if (i >= 0 && i < N) { b[0][i] += l; b[1][i] += r; } };

// One-pole lowpass / highpass in place (mono array)
function lp1(x, fcFn) {
  let y = 0; const out = new Float32Array(x.length);
  for (let i = 0; i < x.length; i++) {
    const fc = typeof fcFn === "function" ? fcFn(i / SR) : fcFn;
    const a = 1 - Math.exp((-2 * Math.PI * fc) / SR);
    y += a * (x[i] - y); out[i] = y;
  }
  return out;
}
// State-variable filter (bandpass / lowpass), time-varying cutoff
function svf(x, fcFn, q, mode = "bp") {
  let low = 0, band = 0; const out = new Float32Array(x.length);
  for (let i = 0; i < x.length; i++) {
    const fc = Math.min(typeof fcFn === "function" ? fcFn(i / SR) : fcFn, SR / 6);
    const f = 2 * Math.sin((Math.PI * fc) / SR);
    low += f * band; const high = x[i] - low - q * band; band += f * high;
    out[i] = mode === "bp" ? band : mode === "lp" ? low : high;
  }
  return out;
}

// Schroeder/Freeverb-style reverb on a stereo buffer → returns wet buffer
function reverb(b, { room = 0.84, damp = 0.35, wet = 1 } = {}) {
  const combs = [1557, 1617, 1491, 1422, 1277, 1356, 1188, 1116];
  const aps = [225, 556, 441, 341];
  const out = buf();
  for (let ch = 0; ch < 2; ch++) {
    const spread = ch ? 23 : 0;
    const inp = b[ch];
    const acc = new Float32Array(N);
    for (const c of combs) {
      const L = Math.round((c + spread) * SR / 44100);
      const d = new Float32Array(L); let idx = 0, filt = 0;
      for (let i = 0; i < N; i++) {
        const o = d[idx]; filt = o * (1 - damp) + filt * damp;
        d[idx] = inp[i] * 0.015 + filt * room; idx = (idx + 1) % L; acc[i] += o;
      }
    }
    let s = acc;
    for (const a of aps) {
      const L = Math.round((a + spread) * SR / 44100);
      const d = new Float32Array(L); let idx = 0; const o2 = new Float32Array(N);
      for (let i = 0; i < N; i++) { const bo = d[idx]; const v = -s[i] + bo; d[idx] = s[i] + bo * 0.5; idx = (idx + 1) % L; o2[i] = v; }
      s = o2;
    }
    for (let i = 0; i < N; i++) out[ch][i] = s[i] * wet;
  }
  return out;
}
function mixInto(dst, src, g = 1) { for (let ch = 0; ch < 2; ch++) for (let i = 0; i < N; i++) dst[ch][i] += src[ch][i] * g; }

// ---------- arrangement ----------
// D minor: Dm9 – Bbmaj7 – Fmaj7(add9) – C6, one chord per bar, loops every 4 bars.
const CHORDS = [
  { root: 38, notes: [50, 53, 57, 60, 64] }, // Dm9  (D F A C E)
  { root: 34, notes: [50, 53, 57, 58, 62] }, // Bbmaj7 (D F A Bb ...)
  { root: 41, notes: [48, 53, 57, 60, 67] }, // Fmaj7add9
  { root: 36, notes: [48, 52, 55, 57, 64] }, // C6
];
const chordAt = (t) => CHORDS[Math.floor(t / BAR) % 4];
const S = TL.scenes;
// Section energy 0..1 drives which layers play
const inRange = (t, [a, b]) => t >= a && t < b;
const drumsOn = (t) => (t >= S.reveal[0] && t < S.position[0]) || t >= S.close[0];
const arpOn = (t) => t >= S.problem[0];
const bassOn = (t) => t >= S.problem[0] + BAR * 1 && !(t >= S.position[0] && t < S.position[0] + BAR * 1.5);

// Sidechain envelope from the kick grid (ducks pad/bass on each beat while drums play)
const duck = (t) => {
  if (!drumsOn(t)) return 1;
  const ph = (t % BEAT) / BEAT;
  return 0.55 + 0.45 * smooth(ph / 0.45);
};

const music = buf();

// --- Pad: detuned saws, filtered, cutoff opens with the arrangement
{
  const padL = new Float32Array(N), padR = new Float32Array(N);
  const phases = new Map();
  for (let i = 0; i < N; i++) {
    const t = i / SR;
    const bar = Math.floor(t / BAR);
    const tb = t - bar * BAR;
    const ch = chordAt(t);
    const prev = CHORDS[(bar + 3) % 4];
    const xf = smooth(tb / 0.25); // short crossfade between chords
    let l = 0, r = 0;
    for (const [set, g] of [[ch.notes, xf], [prev.notes, 1 - xf]]) {
      if (g <= 0) continue;
      set.forEach((m, k) => {
        for (const det of [-0.11, 0.0, 0.12]) {
          const key = `${m}:${det}`;
          const f = mtof(m + det);
          const p = ((phases.get(key) ?? rnd()) + f / SR) % 1;
          phases.set(key, p);
          const saw = 2 * p - 1;
          const pan = 0.5 + 0.35 * Math.sin(k * 1.7 + det * 20);
          l += saw * g * (1 - pan); r += saw * g * pan;
        }
      });
    }
    padL[i] = l; padR[i] = r;
  }
  const cutoff = (t) => {
    let c = 420;
    if (t >= S.problem[0]) c = 420 + 500 * smooth((t - S.problem[0]) / 6);
    if (t >= S.reveal[0]) c = 1500;
    if (t >= S.position[0]) c = 700;
    if (t >= S.position[0] + 2) c = 700 + 1100 * smooth((t - S.position[0] - 2) / 2);
    if (t >= S.close[0]) c = 1800 - 900 * smooth((t - S.close[0]) / 4);
    return c;
  };
  const fl = lp1(lp1(padL, cutoff), cutoff), fr = lp1(lp1(padR, cutoff), cutoff);
  for (let i = 0; i < N; i++) {
    const t = i / SR;
    const fadeIn = smooth(t / 1.2);
    const fadeOut = 1 - smooth((t - (DUR - 2.5)) / 2.5);
    const g = 0.022 * fadeIn * fadeOut * duck(t) * (t >= S.reveal[0] && t < S.position[0] ? 1.05 : 1);
    music[0][i] += fl[i] * g; music[1][i] += fr[i] * g;
  }
}

// --- Sub bass: sine + gentle saturation, 8th-note pulse on chord root
{
  let p = 0;
  for (let i = 0; i < N; i++) {
    const t = i / SR;
    if (!bassOn(t) || t > DUR - 1.0) { continue; }
    const ch = chordAt(t);
    const f = mtof(ch.root);
    p = (p + f / SR) % 1;
    const e8 = (t % (BEAT / 2)) / (BEAT / 2);
    const env = Math.exp(-e8 * 2.2) * 0.8 + 0.2;
    const v = Math.tanh(Math.sin(2 * Math.PI * p) * 1.6) * 0.11 * env * duck(t);
    const fadeLast = t > S.close[0] + 2 ? 1 - smooth((t - S.close[0] - 2) / 1.5) : 1;
    add(music, i, v * fadeLast);
  }
}

// --- Arp pluck: 16ths over chord tones, into a dotted-8th delay
{
  const dry = buf();
  const pattern = [0, 2, 4, 1, 3, 4, 2, 1];
  const step = BEAT / 4;
  for (let s = 0; s * step < DUR - 0.6; s++) {
    const t0 = s * step;
    if (!arpOn(t0)) continue;
    if (inRange(t0, [S.position[0], S.position[0] + BAR * 1.5])) continue; // breakdown breath
    const ch = chordAt(t0);
    const m = ch.notes[pattern[s % 8]] + 12;
    const f = mtof(m);
    const vel = (s % 4 === 0 ? 1 : 0.62) * (t0 < S.reveal[0] ? 0.55 : 0.85);
    const len = sec(0.22);
    const i0 = sec(t0);
    const pan = 0.5 + 0.3 * Math.sin(s * 0.9);
    for (let k = 0; k < len; k++) {
      const tt = k / SR;
      const env = Math.exp(-tt * 18) * smooth(tt / 0.003);
      const tri = 2 * Math.abs(2 * ((f * tt) % 1) - 1) - 1;
      const v = (tri * 0.7 + Math.sin(2 * Math.PI * f * 2 * tt) * 0.3) * env * vel * 0.03;
      add(dry, i0 + k, v * (1 - pan) * 2, v * pan * 2);
    }
  }
  // gentle lowpass + dotted-eighth ping-pong delay
  const dl = lp1(dry[0], 3200), dr = lp1(dry[1], 3200);
  const D = sec(BEAT * 0.75);
  const outL = new Float32Array(N), outR = new Float32Array(N);
  for (let i = 0; i < N; i++) {
    outL[i] = dl[i] + (i >= D ? outR[i - D] * 0.38 : 0);
    outR[i] = dr[i] + (i >= D ? outL[i - D] * 0.38 : 0);
  }
  for (let i = 0; i < N; i++) { music[0][i] += outL[i]; music[1][i] += outR[i]; }
}

// --- Drums: soft kick 4-on-floor, offbeat hats, light clap on 2 & 4
function kick(b, t0, g = 1) {
  const i0 = sec(t0), len = sec(0.4);
  let ph = 0;
  for (let k = 0; k < len; k++) {
    const tt = k / SR;
    const f = 44 + 90 * Math.exp(-tt * 28);
    ph += f / SR;
    const env = Math.exp(-tt * 9) * smooth(tt / 0.002);
    const click = Math.exp(-tt * 400) * 0.15 * noise();
    add(b, i0 + k, (Math.sin(2 * Math.PI * ph) * env + click) * 0.42 * g);
  }
}
function hat(b, t0, g = 1, open = false) {
  const i0 = sec(t0), len = sec(open ? 0.18 : 0.05);
  const n = new Float32Array(len); for (let k = 0; k < len; k++) n[k] = noise();
  const h = svf(n, 9000, 0.6, "hp");
  for (let k = 0; k < len; k++) {
    const tt = k / SR; const env = Math.exp(-tt * (open ? 22 : 70));
    add(b, i0 + k, h[k] * env * 0.045 * g * 0.9, h[k] * env * 0.045 * g * 1.1);
  }
}
function clap(b, t0, g = 1) {
  const i0 = sec(t0), len = sec(0.22);
  const n = new Float32Array(len); for (let k = 0; k < len; k++) n[k] = noise();
  const h = svf(n, 1600, 0.9, "bp");
  for (let k = 0; k < len; k++) {
    const tt = k / SR;
    const env = (Math.exp(-tt * 30) + 0.6 * Math.exp(-Math.max(0, tt - 0.012) * 40) * (tt > 0.012 ? 1 : 0));
    add(b, i0 + k, h[k] * env * 0.09 * g);
  }
}
const drums = buf();
for (let s = 0; s * BEAT < DUR; s++) {
  const t = s * BEAT;
  if (!drumsOn(t) || t > DUR - 2.2) continue;
  const intro = t < S.reveal[0] + BAR; // first bar after the drop: kick only
  kick(drums, t, 1);
  if (!intro) {
    hat(drums, t + BEAT / 2, 1, s % 4 === 3);
    if (s % 4 === 1 || s % 4 === 3) clap(drums, t, 0.8);
    if (s % 2 === 0) hat(drums, t + BEAT * 0.75, 0.45);
  }
}
mixInto(music, drums, 1);

// ---------- SFX (written in the track's key, same space) ----------
const sfx = buf();
function heartbeat(t0) {
  for (const [dt, g, f] of [[0, 1, 58], [0.22, 0.7, 52]]) {
    const i0 = sec(t0 + dt), len = sec(0.25);
    for (let k = 0; k < len; k++) {
      const tt = k / SR;
      const env = Math.exp(-tt * 16) * smooth(tt / 0.004);
      add(sfx, i0 + k, Math.sin(2 * Math.PI * f * tt * (1 + 0.6 * Math.exp(-tt * 30))) * env * 0.34 * g);
    }
  }
}
function whoosh(t0, dur = 0.6, g = 1) {
  // centred on t0: swells in before the cut, tails after
  const start = t0 - dur * 0.7, len = sec(dur);
  const n = new Float32Array(len); for (let k = 0; k < len; k++) n[k] = noise();
  const f = svf(n, (tt) => 300 + 4200 * Math.sin(Math.PI * clamp(tt / dur, 0, 1)), 0.5, "bp");
  const i0 = sec(start);
  for (let k = 0; k < len; k++) {
    const x = k / len; const env = Math.pow(Math.sin(Math.PI * x), 2);
    const pan = 0.2 + 0.6 * x;
    add(sfx, i0 + k, f[k] * env * 0.11 * g * (1 - pan) * 2, f[k] * env * 0.11 * g * pan * 2);
  }
}
function riser(t0, t1) {
  const len = sec(t1 - t0), i0 = sec(t0);
  const n = new Float32Array(len); for (let k = 0; k < len; k++) n[k] = noise();
  const f = svf(n, (tt) => 400 + 6000 * Math.pow(tt / (t1 - t0), 2), 0.35, "bp");
  let ph = 0;
  for (let k = 0; k < len; k++) {
    const x = k / len;
    const env = Math.pow(x, 2.2);
    ph += mtof(62 + 12 * x) / SR; // D rising an octave
    const tone = Math.sin(2 * Math.PI * ph) * 0.25;
    add(sfx, i0 + k, (f[k] * 0.9 + tone * 0.35) * env * 0.08);
  }
}
function impact(t0) {
  const i0 = sec(t0), len = sec(2.2);
  let ph = 0;
  for (let k = 0; k < len; k++) {
    const tt = k / SR;
    const f = 36 + 70 * Math.exp(-tt * 14);
    ph += f / SR;
    const boom = Math.sin(2 * Math.PI * ph) * Math.exp(-tt * 2.6);
    const air = noise() * Math.exp(-tt * 10) * 0.25;
    add(sfx, i0 + k, (boom * 0.45 + air * 0.5) * smooth(tt / 0.003));
  }
  // bright chord shimmer (D5 A5 E6) for the brand moment
  for (const m of [74, 81, 88]) {
    const f = mtof(m);
    for (let k = 0; k < sec(1.8); k++) {
      const tt = k / SR;
      add(sfx, i0 + k, Math.sin(2 * Math.PI * f * tt) * Math.exp(-tt * 2.5) * 0.018);
    }
  }
}
function swell(t0, t1) {
  // reverse-cymbal style breath into the breakdown
  const len = sec(t1 - t0), i0 = sec(t0);
  const n = new Float32Array(len); for (let k = 0; k < len; k++) n[k] = noise();
  const h = svf(n, 7000, 0.7, "hp");
  for (let k = 0; k < len; k++) { const x = k / len; add(sfx, i0 + k, h[k] * Math.pow(x, 3) * 0.06); }
}
function click(t0, g = 1) {
  const i0 = sec(t0), len = sec(0.03);
  for (let k = 0; k < len; k++) {
    const tt = k / SR;
    add(sfx, i0 + k, Math.sin(2 * Math.PI * 1760 * tt) * Math.exp(-tt * 220) * 0.07 * g);
  }
}
function pop(t0, g = 1) {
  const i0 = sec(t0), len = sec(0.09);
  for (let k = 0; k < len; k++) {
    const tt = k / SR;
    const f = 880 * (1 + 0.5 * Math.exp(-tt * 60)); // A5 with a quick blip
    add(sfx, i0 + k, Math.sin(2 * Math.PI * f * tt) * Math.exp(-tt * 45) * 0.05 * g);
  }
}
function typeTick(t0) {
  const i0 = sec(t0), len = sec(0.012);
  for (let k = 0; k < len; k++) add(sfx, i0 + k, noise() * Math.exp(-(k / SR) * 600) * 0.02);
}

const C = TL.sfx;
C.heartbeat.forEach(heartbeat);
C.whoosh.forEach((t) => whoosh(t, 0.6, 1));
(C.softWhoosh || []).forEach((t) => whoosh(t, 0.5, 0.55));
C.riser.forEach(([a, b]) => riser(a, b));
C.impact.forEach(impact);
(C.swell || []).forEach(([a, b]) => swell(a, b));
C.click.forEach((t) => click(t));
(C.pop || []).forEach((t) => pop(t));
C.type.forEach(typeTick);

// Shared space: one reverb send for music + sfx so effects sit in the track
const send = buf();
mixInto(send, music, 0.5);
mixInto(send, sfx, 0.7);
const wet = reverb(send, { room: 0.86, damp: 0.4 });

// Duck the music under real dialogue (TL.voiceDuck = [start, end] in seconds).
const VD = TL.voiceDuck;
if (VD) {
  for (let i = 0; i < N; i++) {
    const t = i / SR;
    const d = 1 - 0.68 * smooth((t - (VD[0] - 0.3)) / 0.3) * (1 - smooth((t - VD[1]) / 0.4));
    music[0][i] *= d; music[1][i] *= d; wet[0][i] *= d; wet[1][i] *= d;
  }
}
const mix = buf();
mixInto(mix, music, 1);
mixInto(mix, sfx, 0.85);
mixInto(mix, wet, 0.32);

// Master: gentle glue + soft clip, normalise peak
function master(b, target = 0.89) {
  let peak = 0;
  for (let ch = 0; ch < 2; ch++) for (let i = 0; i < N; i++) { b[ch][i] = Math.tanh(b[ch][i] * 1.4) / 1.4; peak = Math.max(peak, Math.abs(b[ch][i])); }
  const g = target / (peak || 1);
  for (let ch = 0; ch < 2; ch++) for (let i = 0; i < N; i++) b[ch][i] *= g;
  return g;
}
const musicOnly = buf(); mixInto(musicOnly, music, 1); mixInto(musicOnly, wet, 0.2);
const sfxOnly = buf(); mixInto(sfxOnly, sfx, 0.85);
const gMix = master(mix);
for (let ch = 0; ch < 2; ch++) for (let i = 0; i < N; i++) { musicOnly[ch][i] *= gMix; sfxOnly[ch][i] *= gMix; }

function writeWav(file, b) {
  const data = Buffer.alloc(N * 4);
  for (let i = 0; i < N; i++) {
    data.writeInt16LE(Math.round(clamp(b[0][i], -1, 1) * 32767), i * 4);
    data.writeInt16LE(Math.round(clamp(b[1][i], -1, 1) * 32767), i * 4 + 2);
  }
  const h = Buffer.alloc(44);
  h.write("RIFF", 0); h.writeUInt32LE(36 + data.length, 4); h.write("WAVE", 8);
  h.write("fmt ", 12); h.writeUInt32LE(16, 16); h.writeUInt16LE(1, 20); h.writeUInt16LE(2, 22);
  h.writeUInt32LE(SR, 24); h.writeUInt32LE(SR * 4, 28); h.writeUInt16LE(4, 32); h.writeUInt16LE(16, 34);
  h.write("data", 36); h.writeUInt32LE(data.length, 40);
  fs.writeFileSync(file, Buffer.concat([h, data]));
}
const outDir = path.join(ROOT, "public/audio");
fs.mkdirSync(outDir, { recursive: true });
writeWav(path.join(outDir, "mix.wav"), mix);
writeWav(path.join(outDir, "music-stem.wav"), musicOnly);
writeWav(path.join(outDir, "sfx-stem.wav"), sfxOnly);
console.log(`wrote mix.wav, music-stem.wav, sfx-stem.wav (${DUR}s @ ${SR} Hz)`);
