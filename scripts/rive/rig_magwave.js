// Dr Vix "Wave" rig (magnifier pose): a friendly greeting wave.
// The raised arm holds the magnifying glass, so the wave is that whole arm +
// glass rocking side to side in hello. Reuses the tailwag cutout layers
// (magArm + magGlass are rigid pieces; the tail stays meshed).
// Coordinates are source-image pixels (1254x1254) = artboard coords.
const { mul, localDelta, I } = require('./mat2d');
const { TAU, DEG, smooth, influence } = require('./rigkit');

const DUR = 5.0;
const FPS = 60;
const FRAMES = Math.round(DUR * FPS);   // 300

// ---------------------------------------------------------------- LANDMARKS
const L = {
  root:  [620, 980], ground: [628, 1138],
  torso: [616, 820],
  head:  [600, 626],
  earL:  [470, 252], earLTip: [410, 102],
  earR:  [800, 252], earRTip: [930, 132],
  hair:  [615, 212], hairTop: [615, 188],
  eye:   [510, 462], eyeA: 54, eyeB: 58,
  magLens: [280, 500],
  magArmA: [478, 684],   // where the raised arm meets the body - the wave pivot
  hipArmA: [762, 722], hipPaw: [782, 852],
  tail1: [836, 692], tail2: [950, 806], tail3: [1030, 800], tailTip: [1080, 720],
  steth: [600, 652], stethBell: [492, 792],
};

// ---------------------------------------------------------------- skeleton
const BONES = [
  { name: 'root', pivot: L.root, parent: null,
    shape: { t: 'capsule', a: [620, 1060], b: [620, 620], r: 330 }, base: 0.08 },

  { name: 'ground', pivot: L.ground, parent: null, gain: 2.4,
    shape: { t: 'capsule', a: [470, 1138], b: [800, 1138], r: 165 },
    masks: [{ axis: 'y', from: 1066, to: 1122 }] },

  { name: 'torso', pivot: L.torso, parent: 'root',
    shape: { t: 'capsule', a: [616, 910], b: [616, 610], r: 232 },
    masks: [{ axis: 'y', from: 616, to: 700 }, { axis: 'x', from: 792, to: 740 }] },

  { name: 'head', pivot: L.head, parent: 'torso',
    shape: { t: 'capsule', a: [600, 618], b: [630, 300], r: 270 },
    masks: [{ axis: 'y', from: 682, to: 600 }] },

  { name: 'earL', pivot: L.earL, parent: 'head',
    shape: { t: 'capsule', a: L.earL, b: L.earLTip, r: 92 } },
  { name: 'earR', pivot: L.earR, parent: 'head',
    shape: { t: 'capsule', a: L.earR, b: L.earRTip, r: 92 } },
  { name: 'hair', pivot: L.hair, parent: 'head',
    shape: { t: 'disc', c: L.hairTop, r: 78 } },

  { name: 'blink', pivot: L.eye, parent: 'head', gain: 9, pow: 3,
    shape: { t: 'ellipse', c: L.eye, a: L.eyeA, b: L.eyeB, r: 26 } },

  // The raised arm (rigid cutout) waves; the glass rides it, with a small lens
  // counter-rotation so the "?" stays fairly upright while waving.
  { name: 'magArm', pivot: L.magArmA, parent: 'torso', layer: true },
  { name: 'magGlass', pivot: L.magLens, parent: 'magArm', layer: true },

  { name: 'hipArm', pivot: L.hipArmA, parent: 'torso',
    shape: { t: 'capsule', a: L.hipArmA, b: L.hipPaw, r: 80 },
    masks: [{ axis: 'x', from: 700, to: 738 }] },

  { name: 'tail1', pivot: L.tail1, parent: 'root',
    shape: { t: 'capsule', a: L.tail1, b: L.tail2, r: 122 },
    masks: [{ axis: 'x', from: 774, to: 838 }] },
  { name: 'tail2', pivot: L.tail2, parent: 'tail1',
    shape: { t: 'capsule', a: L.tail2, b: L.tail3, r: 116 } },
  { name: 'tail3', pivot: L.tail3, parent: 'tail2',
    shape: { t: 'capsule', a: L.tail3, b: L.tailTip, r: 104 } },

  { name: 'steth', pivot: L.steth, parent: 'torso',
    shape: { t: 'capsule', a: [606, 656], b: L.stethBell, r: 84 },
    masks: [{ axis: 'y', from: 618, to: 662 }] },
];

const BONE_INDEX = new Map(BONES.map((b, i) => [b.name, i]));
const P = (n) => BONES[BONE_INDEX.get(n)].pivot;

// ---------------------------------------------------------------- motion
const mod = (t) => ((t % DUR) + DUR) % DUR;
const lagged = (f, t, Lg) => f(mod(t - Lg)) - f(t);

const BREATH_PERIOD = 2.5;
const breath = (t) => 0.5 - 0.5 * Math.cos(TAU * t / BREATH_PERIOD);

// --- the greeting wave. Three gentle waves over the loop; amplitude swells to
// full in the middle and eases at the ends, so it never reads mechanical and
// joins frame 0 seamlessly (value + velocity match at the seam).
const WAVE_N = 3;
const AMP_MIN = 0.55;
function wave(t) {
  const u = mod(t) / DUR;
  const amp = AMP_MIN + (1 - AMP_MIN) * (0.5 - 0.5 * Math.cos(TAU * u));
  return amp * Math.sin(TAU * WAVE_N * u);
}
// second harmonic for a touch of paw/wrist life
function wave2(t) { const u = mod(t) / DUR; return Math.sin(2 * TAU * WAVE_N * u); }

// A gentle relaxed tail sway (2 slow swishes), calm - the arm is the focus.
const tailIdle = (t) => Math.sin(TAU * mod(t) / 2.5);

// One natural blink.
const BLINK_AT = 3.3, BLINK_CLOSE = 0.06, BLINK_HOLD = 0.02, BLINK_OPEN = 0.09;
function blinkAmount(t) {
  const d = mod(t - BLINK_AT);
  if (d < BLINK_CLOSE) return smooth(d / BLINK_CLOSE);
  if (d < BLINK_CLOSE + BLINK_HOLD) return 1;
  const o = d - BLINK_CLOSE - BLINK_HOLD;
  if (o < BLINK_OPEN) return 1 - smooth(o / BLINK_OPEN);
  return 0;
}

// Head tips gently with the wave; shared so ears/hair lag it.
function headDrive(t) {
  return { rot: -2.2 * DEG * wave(t), ty: -1.2 * breath(t) };
}

function localAt(name, t) {
  switch (name) {
    case 'root':
      return localDelta({ pivot: P('root'), tx: 1.6 * tailIdle(t), ty: -2.5 * breath(t) });

    case 'torso': {
      const b = breath(t);
      return localDelta({
        pivot: P('torso'),
        rot: -0.8 * DEG * wave(t),          // body gives a touch, opposite the arm
        sx: 1 + 0.012 * b, sy: 1 + 0.020 * b,
      });
    }

    case 'head': {
      const h = headDrive(t);
      return localDelta({ pivot: P('head'), rot: h.rot, ty: h.ty });
    }

    case 'earL': case 'earR': {
      const sgn = name === 'earL' ? 1 : -1;
      const rel = lagged((x) => headDrive(x).rot, t, 0.09);
      const bob = lagged((x) => headDrive(x).ty, t, 0.11);
      return localDelta({ pivot: P(name), rot: 0.9 * rel * sgn, ty: 0.7 * bob });
    }
    case 'hair': {
      const rel = lagged((x) => headDrive(x).rot, t, 0.07);
      const bob = lagged((x) => headDrive(x).ty, t, 0.085);
      return localDelta({ pivot: P('hair'), rot: 1.2 * rel, ty: 0.9 * bob });
    }

    case 'blink':
      return localDelta({ pivot: P('blink'), sy: 1 - 0.42 * blinkAmount(t) });

    // --- the wave: the whole raised arm rocks side to side about the shoulder.
    case 'magArm':
      return localDelta({ pivot: P('magArm'), rot: 13.0 * DEG * wave(t) });
    // the glass rides the arm; counter-rotate a little so the "?" stays fairly
    // upright, plus a hair of wrist follow-through.
    case 'magGlass':
      return localDelta({
        pivot: P('magGlass'),
        rot: (-5.0 * wave(t) + 2.0 * wave(mod(t - 0.06)) + 1.2 * wave2(mod(t - 0.06))) * DEG,
      });

    case 'hipArm':
      return localDelta({ pivot: P('hipArm'), rot: -0.5 * wave(mod(t - 0.06)) * DEG });

    // gentle relaxed tail sway with soft follow-through
    case 'tail1':
      return localDelta({ pivot: P('tail1'), rot: 5.0 * DEG * tailIdle(t) });
    case 'tail2':
      return localDelta({ pivot: P('tail2'), rot: 6.0 * DEG * tailIdle(mod(t - 0.12)) });
    case 'tail3':
      return localDelta({ pivot: P('tail3'), rot: 7.0 * DEG * tailIdle(mod(t - 0.22)) });

    case 'steth': {
      const rel = 0.6 * lagged(breath, t, 0.13) + 0.5 * lagged((x) => -0.8 * DEG * wave(x), t, 0.09);
      return localDelta({ pivot: P('steth'), rot: 2.0 * DEG * rel });
    }

    default:
      return I;
  }
}

function worldDeltas(t) {
  const out = new Map();
  for (const b of BONES) {
    const parentM = b.parent ? out.get(b.parent) : I;
    out.set(b.name, mul(parentM, localAt(b.name, t)));
  }
  return out;
}

// same mesh grid as the tailwag pose (same artwork)
const GRID = {
  x0: 140, x1: 1110, y0: 78, y1: 1160, coarse: 40,
  fineX: [[452, 570, 12], [250, 430, 18], [820, 1090, 20]],
  fineY: [[432, 512, 12], [380, 540, 18], [640, 900, 20]],
};

module.exports = {
  ANIM: 'Wave', GRID, LANDMARKS: L, LAYERS_FILE: 'tailwag_layers.json',
  BONES, BONE_INDEX, DUR, FPS, FRAMES, DEG,
  influence, worldDeltas, localAt,
  breath, wave, blinkAmount, headDrive,
};
