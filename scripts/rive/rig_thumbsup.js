// Dr Vix "Thumbs_Up" rig: a confident, reassuring thumbs-up.
// Coordinates are source-image pixels (1254x1254, y down) = artboard coords.
// Landmarks measured with `node measure.js vix-thumbsup.png`.
const { mul, localDelta, I } = require('./mat2d');
const { TAU, DEG, smooth, influence, piecewise } = require('./rigkit');

const DUR = 5.0;
const FPS = 60;
const FRAMES = Math.round(DUR * FPS);   // 300

// ---------------------------------------------------------------- LANDMARKS
const L = {
  root:      [600, 960],
  ground:    [610, 1168],
  torso:     [600, 820],
  head:      [585, 560],
  earL:      [455, 275], earLTip: [395, 112],
  earR:      [800, 290], earRTip: [895, 150],
  hair:      [600, 210], hairTop: [600, 176],
  eye:       [492, 468], eyeA: 50, eyeB: 54,
  tail1:     [862, 788], tail2: [975, 858], tailTip: [1040, 930],
  steth:     [585, 636], stethBell: [452, 808],
  // thumbs-up arm (viewer's left)
  tuShoulder: [452, 658],
  tuElbow:    [300, 628],
  tuWrist:    [284, 552],
  thumbBase:  [294, 504],
  thumbTip:   [308, 452],
  marks:      [228, 405],
  // other arm, resting on the hip
  rShoulder:  [756, 690],
  rPaw:       [760, 876],
};

// ---------------------------------------------------------------- skeleton
const BONES = [
  { name: 'root', pivot: L.root, parent: null,
    shape: { t: 'capsule', a: [600, 1050], b: [600, 600], r: 340 }, base: 0.08 },

  { name: 'ground', pivot: L.ground, parent: null, gain: 2.4,
    shape: { t: 'capsule', a: [450, 1170], b: [790, 1170], r: 170 },
    masks: [{ axis: 'y', from: 1090, to: 1150 }] },

  { name: 'torso', pivot: L.torso, parent: 'root',
    shape: { t: 'capsule', a: [600, 900], b: [600, 600], r: 240 },
    masks: [{ axis: 'y', from: 540, to: 628 }] },

  { name: 'head', pivot: L.head, parent: 'torso',
    shape: { t: 'capsule', a: [585, 552], b: [640, 250], r: 270 },
    masks: [{ axis: 'y', from: 636, to: 556 }] },

  { name: 'earL', pivot: L.earL, parent: 'head',
    shape: { t: 'capsule', a: L.earL, b: L.earLTip, r: 92 } },
  { name: 'earR', pivot: L.earR, parent: 'head',
    shape: { t: 'capsule', a: L.earR, b: L.earRTip, r: 92 } },
  { name: 'hair', pivot: L.hair, parent: 'head',
    shape: { t: 'disc', c: L.hairTop, r: 76 } },

  // Tight, high-gain, sharp-tailed so the rigid monocle ring never deforms.
  { name: 'blink', pivot: L.eye, parent: 'head', gain: 9, pow: 3,
    shape: { t: 'ellipse', c: L.eye, a: L.eyeA, b: L.eyeB, r: 26 } },

  // --- thumbs-up arm: three RIGID cutout layers (fist layer carries the thumb).
  { name: 'armTuA', pivot: L.tuShoulder, parent: 'torso', layer: true },
  { name: 'armTuF', pivot: L.tuElbow, parent: 'armTuA', layer: true },
  { name: 'armTuP', pivot: L.tuWrist, parent: 'armTuF', layer: true },

  // emphasis marks: travel with the fist and pop on the pump
  { name: 'marks', pivot: L.marks, parent: 'armTuP', gain: 1.6,
    shape: { t: 'disc', c: L.marks, r: 90 },
    masks: [{ axis: 'x', from: 322, to: 296 }] },

  // --- resting arm on the hip (very small settle)
  { name: 'armR', pivot: L.rShoulder, parent: 'torso',
    shape: { t: 'capsule', a: L.rShoulder, b: L.rPaw, r: 88 },
    masks: [{ axis: 'x', from: 690, to: 730 }] },

  { name: 'tail1', pivot: L.tail1, parent: 'root',
    shape: { t: 'capsule', a: L.tail1, b: L.tail2, r: 112 },
    masks: [{ axis: 'x', from: 792, to: 860 }] },
  { name: 'tail2', pivot: L.tail2, parent: 'tail1',
    shape: { t: 'capsule', a: L.tail2, b: L.tailTip, r: 104 } },

  { name: 'steth', pivot: L.steth, parent: 'torso',
    shape: { t: 'capsule', a: [590, 640], b: L.stethBell, r: 86 },
    masks: [{ axis: 'y', from: 616, to: 660 }] },
];

const BONE_INDEX = new Map(BONES.map((b, i) => [b.name, i]));
const P = (n) => BONES[BONE_INDEX.get(n)].pivot;

// ---------------------------------------------------------------- motion
const mod = (t) => ((t % DUR) + DUR) % DUR;
const lagged = (f, t, Lg) => f(mod(t - Lg)) - f(t);

const BREATH_PERIOD = 2.5;   // 2 breaths per loop
const TAIL_PERIOD = 2.5;     // 2 swishes per loop
const breath = (t) => 0.5 - 0.5 * Math.cos(TAU * t / BREATH_PERIOD);
const tailWave = (t) => Math.sin(TAU * t / TAIL_PERIOD);

// --- the gesture. One value drives the whole thumbs-up. Smoothstep between
// knots eases in/out at every point, and the endpoints sit at 0 with zero
// velocity, so frame 0 and frame 300 are identical.
//   0.00-0.35 idle
//   0.35-0.60 small anticipation dip (arm loads, thumb cocks)
//   0.60-1.05 confident pump up, overshooting past the hold
//   1.05-1.30 settle onto the proud hold
//   1.30-3.50 hold, drifting down a hair
//   3.50-4.55 relax back to neutral
const gesture = piecewise([
  [0.00, 0], [0.35, 0], [0.58, -0.14],
  [0.78, 0.55], [1.05, 1.12], [1.30, 0.92],
  [3.50, 0.80], [4.20, 0.20], [4.55, 0], [5.00, 0],
]);

// A crisp upward bounce of the whole body right after the pump.
function bounce(t) {
  const tau = t - 1.02;
  if (tau < 0 || tau > 1.5) return 0;
  return Math.exp(-3.6 * tau) * Math.sin(TAU * 2.0 * tau);
}

// Emphasis marks pop: a short scale pulse timed to the pump peak.
function markPop(t) {
  const c = 1.06, h = 0.34;
  const u = (t - (c - h)) / (2 * h);
  return (u > 0 && u < 1) ? Math.sin(Math.PI * u) : 0;
}

// A tiny happy head bob mid-hold, on top of the gesture nod.
const NODS = [[2.15, 0.5, 0.5], [2.95, 0.5, 0.4]];
function bob(t) {
  let v = 0;
  for (const [c, hw, amp] of NODS) {
    const u = (t - (c - hw)) / (2 * hw);
    if (u > 0 && u < 1) v += amp * Math.sin(Math.PI * u);
  }
  return v;
}

// One quick blink, placed late in the hold.
const BLINK_AT = 3.75, BLINK_CLOSE = 0.055, BLINK_HOLD = 0.02, BLINK_OPEN = 0.085;
function blinkAmount(t) {
  const d = mod(t - BLINK_AT);
  if (d < BLINK_CLOSE) return smooth(d / BLINK_CLOSE);
  if (d < BLINK_CLOSE + BLINK_HOLD) return 1;
  const o = d - BLINK_CLOSE - BLINK_HOLD;
  if (o < BLINK_OPEN) return 1 - smooth(o / BLINK_OPEN);
  return 0;
}

// Shared head motion so the ears and hair can lag exactly this.
// The gesture gives a slight chin-up nod; `bob` adds the mid-hold bobs.
function headDrive(t) {
  const g = gesture(t);
  return {
    rot: (-1.6 * g + 1.1 * bob(t)) * DEG,
    ty: -1.2 * breath(t) - 3.2 * Math.max(0, g) + 1.4 * bob(t),
  };
}

function localAt(name, t) {
  const g = gesture(t);
  switch (name) {
    case 'root':
      return localDelta({
        pivot: P('root'),
        tx: 1.4 * tailWave(t) * 0.5,
        ty: -2.5 * breath(t) - 4.0 * bounce(t),
      });

    case 'torso': {
      const b = breath(t);
      return localDelta({
        pivot: P('torso'),
        // small forward lean into the gesture; chest expands on the breath
        rot: (2.0 * Math.max(0, g)) * DEG,
        sx: 1 + 0.012 * b, sy: 1 + 0.020 * b,
      });
    }

    case 'head': {
      const h = headDrive(t);
      return localDelta({ pivot: P('head'), rot: h.rot, ty: h.ty });
    }

    case 'earL': case 'earR': {
      const sgn = name === 'earL' ? 1 : -1;
      const rel = lagged((x) => headDrive(x).rot, t, 0.085);
      const bobY = lagged((x) => headDrive(x).ty, t, 0.10);
      return localDelta({ pivot: P(name), rot: 0.9 * rel * sgn, ty: 0.7 * bobY });
    }
    case 'hair': {
      const rel = lagged((x) => headDrive(x).rot, t, 0.065);
      const bobY = lagged((x) => headDrive(x).ty, t, 0.08);
      return localDelta({ pivot: P('hair'), rot: 1.2 * rel, ty: 0.9 * bobY });
    }

    case 'blink':
      // Partial close - the rigid monocle sits close to the eye. See NOTES.md.
      return localDelta({ pivot: P('blink'), sy: 1 - 0.42 * blinkAmount(t) });

    // --- thumbs-up pump. Shoulder-dominant lift so the arm swings as a unit;
    // small forearm/wrist follow-through. Feathered cut edges keep seams soft.
    case 'armTuA':
      return localDelta({ pivot: P('armTuA'), rot: -7.0 * g * DEG });
    case 'armTuF':
      return localDelta({ pivot: P('armTuF'), rot: -2.4 * gesture(mod(t - 0.03)) * DEG });
    case 'armTuP':
      return localDelta({ pivot: P('armTuP'), rot: -2.4 * gesture(mod(t - 0.05)) * DEG });

    case 'marks': {
      // ride the fist, and pulse outward on the pump
      const s = 1 + 0.18 * markPop(t);
      return localDelta({ pivot: P('marks'), sx: s, sy: s });
    }

    case 'armR': {
      // the resting arm just gives a little on the body bounce
      return localDelta({ pivot: P('armR'), rot: -1.0 * bounce(t) * DEG });
    }

    case 'tail1':
      return localDelta({ pivot: P('tail1'), rot: (2.6 * tailWave(t) + 2.2 * Math.max(0, g)) * DEG });
    case 'tail2':
      return localDelta({ pivot: P('tail2'), rot: (3.4 * tailWave(mod(t - 0.13)) + 3.0 * Math.max(0, gesture(mod(t - 0.1)))) * DEG });

    case 'steth': {
      const rel = lagged(bounce, t, 0.09) + 0.5 * lagged(breath, t, 0.13)
        + 0.6 * lagged((x) => Math.max(0, gesture(x)), t, 0.08);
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
  x0: 150, x1: 1080, y0: 84, y1: 1210, coarse: 40,
  fineX: [[440, 548, 11], [400, 600, 20], [230, 420, 18]],
  fineY: [[418, 522, 11], [380, 540, 20], [110, 400, 20], [440, 720, 18]],
};

module.exports = {
  ANIM: 'Thumbs_Up', GRID, LANDMARKS: L, LAYERS_FILE: 'thumbsup_layers.json',
  BONES, BONE_INDEX, DUR, FPS, FRAMES, DEG,
  influence, worldDeltas, localAt,
  breath, gesture, bounce, bob, markPop, blinkAmount, headDrive,
};
