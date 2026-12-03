// Dr Vix rig definition: skeleton, influence regions, and the motion model.
// All coordinates are source-image pixels (1024x1024, y down), which are also
// the artboard's coordinates (artboard origin 0,0).
const { mul, translate, localDelta, I } = require('./mat2d');

const DUR = 5.0;      // seconds - every periodic component's period divides this
const FPS = 60;
const FRAMES = Math.round(DUR * FPS);   // 300
const DEG = Math.PI / 180;

// ---------------------------------------------------------------- skeleton
// `pivot` is the bone's rest position (its rest world transform is translate(pivot)).
// `parent` is the MOTION parent - used to compose baked world deltas. The Rive
// bones themselves are all flat RootBones under the artboard, so we are free to
// pick anatomically correct pivots instead of being forced tip-to-tip.
// `shape`/`masks` define the vertex influence region.
const BONES = [
  { name: 'root', pivot: [512, 806], parent: null,
    shape: { t: 'capsule', a: [512, 900], b: [512, 470], r: 300 }, base: 0.08 },

  // Static anchor: keeps the feet and their contact shadow planted while the
  // body sways above them, so the sway reads as a weight shift, not a slide.
  { name: 'ground', pivot: [512, 884], parent: null, gain: 2.4,
    shape: { t: 'capsule', a: [330, 884], b: [700, 884], r: 150 },
    masks: [{ axis: 'y', from: 812, to: 872 }] },

  { name: 'torso', pivot: [512, 772], parent: 'root',
    shape: { t: 'capsule', a: [512, 780], b: [512, 500], r: 210 },
    masks: [{ axis: 'y', from: 430, to: 520 }] },

  { name: 'head', pivot: [505, 470], parent: 'torso',
    shape: { t: 'capsule', a: [508, 462], b: [545, 250], r: 215 },
    masks: [{ axis: 'y', from: 545, to: 468 }] },

  { name: 'earL', pivot: [403, 252], parent: 'head',
    shape: { t: 'capsule', a: [403, 258], b: [357, 80], r: 74 } },
  { name: 'earR', pivot: [668, 262], parent: 'head',
    shape: { t: 'capsule', a: [668, 268], b: [752, 88], r: 74 } },
  { name: 'hair', pivot: [545, 198], parent: 'head',
    shape: { t: 'disc', c: [545, 158], r: 60 } },

  // Fitted to the eye itself and feathered over only ~20px, so the squash dies
  // out before the monocle ring - the ring is rigid glass and must not deform.
  // High gain so it still wins over the head bone across the whole eye.
  { name: 'blink', pivot: [430, 337], parent: 'head', gain: 9, pow: 3,
    shape: { t: 'ellipse', c: [430, 337], a: 38, b: 41, r: 22 } },

  // The raised arm is three RIGID cutout layers (see wave_layers.json), so it
  // articulates as solid pieces with no mesh warp. Pivots = the cut joints.
  { name: 'armUpper', pivot: [424, 548], parent: 'torso', layer: true },
  { name: 'armFore', pivot: [356, 482], parent: 'armUpper', layer: true },
  { name: 'armPaw', pivot: [300, 416], parent: 'armFore', layer: true },

  { name: 'armLow', pivot: [632, 648], parent: 'torso',
    shape: { t: 'disc', c: [628, 676], r: 62 } },

  { name: 'tail1', pivot: [700, 726], parent: 'root',
    shape: { t: 'capsule', a: [700, 726], b: [786, 646], r: 94 },
    masks: [{ axis: 'x', from: 640, to: 710 }] },
  { name: 'tail2', pivot: [786, 646], parent: 'tail1',
    shape: { t: 'capsule', a: [786, 646], b: [838, 552], r: 88 } },

  { name: 'steth', pivot: [446, 518], parent: 'torso',
    shape: { t: 'capsule', a: [446, 524], b: [392, 618], r: 74 },
    masks: [{ axis: 'y', from: 500, to: 545 }] },
];

const BONE_INDEX = new Map(BONES.map((b, i) => [b.name, i]));

// ---------------------------------------------------------------- helpers
const { TAU, clamp01, smooth, ramp, distToShape, influence } = require('./rigkit');

// ---------------------------------------------------------------- motion model
// Every periodic component has a period that divides DUR exactly, so frame 0 and
// frame FRAMES land on identical poses (seamless loop, no popping).

const BREATH_PERIOD = 2.5;                 // 2 breaths per loop
const SWAY_PERIOD = 5.0;                   // 1 sway per loop
const TAIL_PERIOD = 2.5;                   // 2 swishes per loop

// 0 -> 1 -> 0 over each breath period, zero-derivative at the seam
const breath = (t) => 0.5 - 0.5 * Math.cos(TAU * t / BREATH_PERIOD);
const sway = (t) => Math.sin(TAU * t / SWAY_PERIOD);
const tailWave = (t) => Math.sin(TAU * t / TAIL_PERIOD);

// --- wave: 3 gentle cycles inside a window, eased in and out, amplitude varied
// per cycle so the rhythm never reads as mechanical.
const W_T0 = 0.35, W_T1 = 4.55, W_CYCLES = 3;
const CYCLE_AMP = [1.0, 0.86, 0.97];
function wave(t) {
  if (t <= W_T0 || t >= W_T1) return 0;
  const u = (t - W_T0) / (W_T1 - W_T0);
  const env = Math.min(1, smooth(u / 0.14), smooth((1 - u) / 0.17));
  // smoothly blend between per-cycle amplitudes
  const cf = u * W_CYCLES;
  const i = Math.min(W_CYCLES - 1, Math.floor(cf));
  const frac = cf - i;
  const a0 = CYCLE_AMP[i], a1 = CYCLE_AMP[Math.min(W_CYCLES - 1, i + 1)];
  const amp = a0 + (a1 - a0) * smooth(frac);
  return env * amp * Math.sin(TAU * W_CYCLES * u);
}
// second harmonic, used for the extra paw tilt within each wave
function wave2(t) {
  if (t <= W_T0 || t >= W_T1) return 0;
  const u = (t - W_T0) / (W_T1 - W_T0);
  const env = Math.min(1, smooth(u / 0.14), smooth((1 - u) / 0.17));
  return env * Math.sin(2 * TAU * W_CYCLES * u);
}

// Secondary (follow-through) motion: how far a lagging part trails its driver.
// The difference of a lagged signal naturally overshoots then settles, which is
// exactly the "tiny bounce after the head moves" behaviour we want.
const lagged = (f, t, L) => f(mod(t - L)) - f(t);
const mod = (t) => ((t % DUR) + DUR) % DUR;   // keeps lag continuous across the seam

// --- blink: one quick, smoothly eased blink per loop, only the open eye.
const BLINK_AT = 2.15, BLINK_CLOSE = 0.055, BLINK_HOLD = 0.02, BLINK_OPEN = 0.085;
function blinkAmount(t) {
  const d = mod(t - BLINK_AT);
  if (d < BLINK_CLOSE) return smooth(d / BLINK_CLOSE);
  if (d < BLINK_CLOSE + BLINK_HOLD) return 1;
  const o = d - BLINK_CLOSE - BLINK_HOLD;
  if (o < BLINK_OPEN) return 1 - smooth(o / BLINK_OPEN);
  return 0;
}

// Local delta for each bone at time t, in its own pivot's frame.
function localAt(name, t) {
  const P = (n) => BONES[BONE_INDEX.get(n)].pivot;
  switch (name) {
    case 'root':
      // whole-body gentle sway + the vertical lift of breathing
      return localDelta({ pivot: P('root'), tx: 2.0 * sway(t), ty: -2.5 * breath(t) });

    case 'torso': {
      // chest expands from the waist; slight lean into the sway
      const b = breath(t);
      return localDelta({
        pivot: P('torso'), rot: 0.7 * DEG * sway(t),
        sx: 1 + 0.011 * b, sy: 1 + 0.016 * b,
      });
    }

    case 'head': {
      // follows the wave with small rotation, plus a bob on the breath
      return localDelta({
        pivot: P('head'), rot: 2.2 * DEG * wave(t),
        ty: -1.2 * breath(t),
      });
    }

    case 'earL': case 'earR': {
      const sgn = name === 'earL' ? 1 : -1;
      const rel = lagged((x) => 2.2 * DEG * wave(x), t, 0.085);
      const bob = lagged((x) => -1.2 * breath(x), t, 0.10);
      return localDelta({ pivot: P(name), rot: 0.85 * rel * sgn, ty: 0.7 * bob });
    }

    case 'hair': {
      const rel = lagged((x) => 2.2 * DEG * wave(x), t, 0.065);
      const bob = lagged((x) => -1.2 * breath(x), t, 0.08);
      return localDelta({ pivot: P('hair'), rot: 1.15 * rel, ty: 0.9 * bob });
    }

    case 'blink':
      return localDelta({ pivot: P('blink'), sy: 1 - 0.42 * blinkAmount(t) });

    // --- the wave. Shoulder-dominant so the whole arm swings together (the
    // elbow/wrist seams barely move); feathered cut edges keep them soft.
    case 'armUpper':
      return localDelta({ pivot: P('armUpper'), rot: 12.0 * DEG * wave(t) });
    case 'armFore':
      return localDelta({ pivot: P('armFore'), rot: 3.0 * DEG * wave(mod(t - 0.06)) });
    case 'armPaw':
      return localDelta({
        pivot: P('armPaw'),
        rot: 4.0 * DEG * wave(mod(t - 0.12)) + 2.0 * DEG * wave2(mod(t - 0.12)),
      });
    case 'armLow':
      return I;   // the resting arm stays put

    case 'tail1':
      return localDelta({ pivot: P('tail1'), rot: 3.2 * DEG * tailWave(t) });
    case 'tail2':
      return localDelta({ pivot: P('tail2'), rot: 4.0 * DEG * tailWave(mod(t - 0.13)) });

    case 'steth': {
      // trails the body's horizontal motion; deliberately tiny
      const rel = lagged(sway, t, 0.16);
      return localDelta({ pivot: P('steth'), rot: 1.7 * DEG * rel });
    }

    default:
      return I;
  }
}

// Composed world delta per bone (parent motion x own local motion).
function worldDeltas(t) {
  const out = new Map();
  for (const b of BONES) {
    const parentM = b.parent ? out.get(b.parent) : I;
    out.set(b.name, mul(parentM, localAt(b.name, t)));
  }
  return out;
}

// Mesh grid: extent plus where to refine. Finest sampling sits on the eye,
// where the blink squash needs clean geometry, then the ears and the arm.
const GRID = {
  x0: 150, x1: 892, y0: 28, y1: 942, coarse: 34,
  fineX: [[386, 476, 9], [350, 512, 17], [180, 352, 17]],
  fineY: [[294, 382, 9], [262, 400, 17], [50, 294, 17]],
};

module.exports = {
  ANIM: 'Idle_Wave', GRID, LAYERS_FILE: 'wave_layers.json',
  BONES, BONE_INDEX, DUR, FPS, FRAMES, DEG,
  influence, worldDeltas, localAt,
  breath, sway, wave, blinkAmount,
};
