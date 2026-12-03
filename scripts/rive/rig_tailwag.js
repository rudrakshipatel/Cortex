// Dr Vix "Happy_Tail_Wag" rig: a big, happy, fluffy tail wag.
// Coordinates are source-image pixels (1254x1254, y down) = artboard coords.
// Landmarks measured with `node measure.js vix-tailwag.png`.
//
// The tail is the star: three segments (base -> mid -> tip) with the tip lagging
// the base for soft follow-through, an amplitude that swells and eases, and a
// wag speed that varies naturally - all while joining frame 0 seamlessly.
const { mul, localDelta, I } = require('./mat2d');
const { TAU, DEG, smooth, influence } = require('./rigkit');
const sparkles = require('./sparkles');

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
  eye:   [510, 462], eyeA: 54, eyeB: 58,   // open eye (right eye winks - untouched)
  magLens: [280, 500],   // "?" centre - glass sway rotates about this
  magGrip: [366, 700], magTip: [400, 784],
  magArmA: [478, 684],
  sparkle: [318, 360],   // painted sparkles near the lens
  hipArmA: [762, 722], hipPaw: [782, 852],
  // the fluffy tail, base -> mid -> tip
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

  // --- magnifying glass arm as RIGID cutout layers; the glass layer pivots at
  // the lens centre so its sway leaves the "?" put. (The tail stays meshed - a
  // fluffy tail reads better deforming than as rigid segments.)
  { name: 'magArm', pivot: L.magArmA, parent: 'torso', layer: true },
  { name: 'magGlass', pivot: L.magLens, parent: 'magArm', layer: true },

  // --- arm resting on the hip
  { name: 'hipArm', pivot: L.hipArmA, parent: 'torso',
    shape: { t: 'capsule', a: L.hipArmA, b: L.hipPaw, r: 80 },
    masks: [{ axis: 'x', from: 700, to: 738 }] },

  // --- the fluffy tail (primary motion). Masked off the body so the wag never
  // drags the coat or the back leg.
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

// --- the wag. `wag(t)` is a unit side-to-side signal in [-1, 1] whose:
//   - PHASE completes exactly N cycles over the loop but speeds up in the
//     middle and eases at the ends (natural, non-mechanical timing), and
//   - AMPLITUDE swells from gentle at the ends to full in the middle.
// Because sin(phase)=0 and amplitude, phase-speed all match at t=0 and t=DUR,
// the loop is seamless in value AND velocity.
const WAG_N = 6;          // full wags over the loop
const SPEED_VARY = 0.55;  // how much the wag speeds up mid-loop
const AMP_MIN = 0.5;      // gentle wag at the ends
function wagPhase(u) { return TAU * WAG_N * u - WAG_N * SPEED_VARY * Math.sin(TAU * u); }
function wagAmp(u) { return AMP_MIN + (1 - AMP_MIN) * (0.5 - 0.5 * Math.cos(TAU * u)); }
function wag(t) {
  const u = mod(t) / DUR;
  return wagAmp(u) * Math.sin(wagPhase(u));
}

// One natural blink.
const BLINK_AT = 3.2, BLINK_CLOSE = 0.06, BLINK_HOLD = 0.02, BLINK_OPEN = 0.09;
function blinkAmount(t) {
  const d = mod(t - BLINK_AT);
  if (d < BLINK_CLOSE) return smooth(d / BLINK_CLOSE);
  if (d < BLINK_CLOSE + BLINK_HOLD) return 1;
  const o = d - BLINK_CLOSE - BLINK_HOLD;
  if (o < BLINK_OPEN) return 1 - smooth(o / BLINK_OPEN);
  return 0;
}

// Body sways opposite the tail; head follows the body. Shared for ear/hair lag.
function headDrive(t) {
  // small secondary sway in sympathy with the torso; the two compose to ~±2 deg
  return {
    rot: (-0.5 * wag(mod(t - 0.05))) * DEG,
    ty: -1.2 * breath(t),
  };
}

function localAt(name, t) {
  switch (name) {
    case 'root':
      return localDelta({ pivot: P('root'), ty: -2.5 * breath(t) });

    case 'torso': {
      const b = breath(t);
      return localDelta({
        pivot: P('torso'),
        rot: -1.6 * wag(t) * DEG,          // ~1-2 deg opposite the tail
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

    // Magnifier gives a tiny delayed sway; the glass rotates about the lens
    // centre so the "?" holds still. (The tail is the star and stays meshed.)
    case 'magArm':
      return localDelta({ pivot: P('magArm'), rot: 0.5 * wag(mod(t - 0.08)) * DEG });
    case 'magGlass':
      return localDelta({ pivot: P('magGlass'), rot: 1.2 * wag(mod(t - 0.12)) * DEG });

    case 'hipArm':
      return localDelta({ pivot: P('hipArm'), rot: -0.6 * wag(mod(t - 0.06)) * DEG });

    // --- the tail. Base leads; mid and tip lag and add swing, so the tip whips
    // softly behind the base. World amplitudes land near base 18, mid 24, tip 30.
    case 'tail1':
      return localDelta({ pivot: P('tail1'), rot: 18.0 * wag(t) * DEG });
    case 'tail2':
      return localDelta({ pivot: P('tail2'), rot: 8.0 * wag(mod(t - 0.055)) * DEG });
    case 'tail3':
      return localDelta({ pivot: P('tail3'), rot: 9.0 * wag(mod(t - 0.115)) * DEG });

    case 'steth': {
      const rel = 0.7 * lagged((x) => -1.6 * wag(x), t, 0.08)
        + 0.5 * lagged(breath, t, 0.13);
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

const GRID = {
  x0: 140, x1: 1110, y0: 78, y1: 1160, coarse: 40,
  fineX: [[452, 570, 12], [250, 430, 18], [820, 1090, 20]],
  fineY: [[432, 512, 12], [380, 540, 18], [640, 900, 20]],
};

// One gentle sparkle twinkle near the lens, fading in and out once per loop.
const PARTICLES = sparkles.build(L.sparkle, [1.9], 2, 91, {
  twinkle: true, fan: -0.35, spread: 0.7, dist: [8, 46], size: [26, 40],
  rise: [6, 16], peak: [0.9, 1.15], up: [0.42, 0.5], life: [1.3, 1.5],
  jitter: 0.12, plusHalf: false,
  colors: ['#FFFFFF', '#EAF6FF', '#D6F0FF'],
});

module.exports = {
  ANIM: 'Happy_Tail_Wag', GRID, LANDMARKS: L, LAYERS_FILE: 'tailwag_layers.json',
  BONES, BONE_INDEX, DUR, FPS, FRAMES, DEG,
  influence, worldDeltas, localAt,
  PARTICLES, particleAt: sparkles.stateAt,
  breath, wag, blinkAmount, headDrive,
};
