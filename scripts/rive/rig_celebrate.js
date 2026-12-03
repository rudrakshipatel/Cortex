// Dr Vix "Success_Celebration" rig: pops a confetti cannon.
// Coordinates are source-image pixels (1254x1254, y down) = artboard coords.
// Landmarks measured with `node measure.js vix-confetti.png`.
const { mul, localDelta, I } = require('./mat2d');
const { TAU, DEG, smooth, influence, piecewise } = require('./rigkit');
const confetti = require('./confetti');

const DUR = 5.0;
const FPS = 60;
const FRAMES = Math.round(DUR * FPS);   // 300

// ---------------------------------------------------------------- LANDMARKS
const L = {
  root:      [600, 980],
  ground:    [600, 1075],
  torso:     [600, 950],
  head:      [600, 620],
  earL:      [510, 350], earLTip: [462, 130],
  earR:      [790, 380], earRTip: [952, 202],
  hair:      [655, 305], hairTop: [660, 252],
  eye:       [535, 427], eyeA: 42, eyeB: 46,
  tail1:     [800, 910], tail2: [900, 810], tailTip: [980, 715],
  steth:     [610, 645], stethBell: [500, 770],
  // left arm holding the cannon
  canShoulder: [480, 655],
  canElbow:    [412, 678],
  canPaw:      [338, 695],
  cannonMid:   [295, 615],
  cannonMouth: [238, 500],
  // right arm, raised and celebrating
  celShoulder: [762, 652],
  celElbow:    [852, 600],
  celWrist:    [906, 556],
  celPaw:      [962, 502],
};

// ---------------------------------------------------------------- skeleton
const BONES = [
  { name: 'root', pivot: L.root, parent: null,
    shape: { t: 'capsule', a: [600, 1060], b: [600, 620], r: 340 }, base: 0.08 },

  { name: 'ground', pivot: L.ground, parent: null, gain: 2.4,
    shape: { t: 'capsule', a: [440, 1078], b: [800, 1078], r: 165 },
    masks: [{ axis: 'y', from: 1000, to: 1060 }] },

  { name: 'torso', pivot: L.torso, parent: 'root',
    shape: { t: 'capsule', a: [600, 965], b: [600, 660], r: 235 },
    masks: [{ axis: 'y', from: 580, to: 672 }] },

  { name: 'head', pivot: L.head, parent: 'torso',
    shape: { t: 'capsule', a: [600, 612], b: [660, 320], r: 265 },
    masks: [{ axis: 'y', from: 706, to: 618 }] },

  { name: 'earL', pivot: L.earL, parent: 'head',
    shape: { t: 'capsule', a: L.earL, b: L.earLTip, r: 92 } },
  { name: 'earR', pivot: L.earR, parent: 'head',
    shape: { t: 'capsule', a: L.earR, b: L.earRTip, r: 92 } },
  { name: 'hair', pivot: L.hair, parent: 'head',
    shape: { t: 'disc', c: L.hairTop, r: 74 } },

  // Tight, high-gain, sharp-tailed so the rigid monocle ring never deforms.
  { name: 'blink', pivot: L.eye, parent: 'head', gain: 9, pow: 3,
    shape: { t: 'ellipse', c: L.eye, a: L.eyeA, b: L.eyeB, r: 24 } },

  // --- left arm + cannon as RIGID cutout layers (the arm that takes the recoil)
  { name: 'armCanA', pivot: L.canShoulder, parent: 'torso', layer: true },
  { name: 'armCanF', pivot: L.canElbow, parent: 'armCanA', layer: true },
  { name: 'armCanP', pivot: L.canPaw, parent: 'armCanF', layer: true },
  { name: 'cannon', pivot: L.canPaw, parent: 'armCanP', layer: true },

  // --- right arm, the "yes!" gesture, as rigid layers
  { name: 'armCelA', pivot: L.celShoulder, parent: 'torso', layer: true },
  { name: 'armCelF', pivot: L.celElbow, parent: 'armCelA', layer: true },
  { name: 'armCelP', pivot: L.celWrist, parent: 'armCelF', layer: true },

  { name: 'tail1', pivot: L.tail1, parent: 'root',
    shape: { t: 'capsule', a: L.tail1, b: L.tail2, r: 112 },
    masks: [{ axis: 'x', from: 736, to: 806 }] },
  { name: 'tail2', pivot: L.tail2, parent: 'tail1',
    shape: { t: 'capsule', a: L.tail2, b: L.tailTip, r: 104 } },

  { name: 'steth', pivot: L.steth, parent: 'torso',
    shape: { t: 'capsule', a: [606, 652], b: L.stethBell, r: 92 },
    masks: [{ axis: 'y', from: 624, to: 668 }] },
];

const BONE_INDEX = new Map(BONES.map((b, i) => [b.name, i]));
const P = (n) => BONES[BONE_INDEX.get(n)].pivot;

// ---------------------------------------------------------------- motion
const mod = (t) => ((t % DUR) + DUR) % DUR;
const lagged = (f, t, Lg) => f(mod(t - Lg)) - f(t);

const BREATH_PERIOD = 2.5;
const TAIL_PERIOD = 2.5;
const breath = (t) => 0.5 - 0.5 * Math.cos(TAU * t / BREATH_PERIOD);
const tailWave = (t) => Math.sin(TAU * t / TAIL_PERIOD);

const T_POP = confetti.T_POP;   // 0.85

// Anticipation: winds up from 0.45s, released the instant the cannon fires.
const anticip = piecewise([
  [0.00, 0], [0.45, 0], [0.80, 1], [T_POP, 1], [0.94, 0], [5.00, 0],
]);

// Recoil: a sharp kick that rings down. Damped oscillator, zero before the pop
// and effectively zero well before the loop closes.
function recoil(t) {
  const tau = t - T_POP;
  if (tau < 0 || tau > 1.4) return 0;
  return Math.exp(-6.2 * tau) * Math.sin(TAU * 4.2 * tau);
}
// The upward bounce of the whole body: slower and softer than the recoil.
function bounce(t) {
  const tau = t - T_POP;
  if (tau < 0 || tau > 1.8) return 0;
  return Math.exp(-3.4 * tau) * Math.sin(TAU * 1.9 * tau);
}

// One small two-pump "yes!" gesture, well after the burst.
const YES_T0 = 1.45, YES_T1 = 2.45;
function yes(t) {
  if (t <= YES_T0 || t >= YES_T1) return 0;
  const u = (t - YES_T0) / (YES_T1 - YES_T0);
  const env = Math.min(1, smooth(u / 0.18), smooth((1 - u) / 0.22));
  return env * Math.sin(TAU * 2 * u);
}

// A small happy nod once the arm settles.
const NODS = [[2.62, 0.24, 1.0]];
function nod(t) {
  let v = 0;
  for (const [c, h, amp] of NODS) {
    const u = (t - (c - h)) / (2 * h);
    if (u > 0 && u < 1) v += amp * Math.sin(Math.PI * u);
  }
  return v;
}

// One larger celebratory tail swish straight after the pop, on top of the idle.
const TAIL_T0 = 0.92, TAIL_T1 = 2.05;
function tailBoost(t) {
  if (t <= TAIL_T0 || t >= TAIL_T1) return 0;
  const u = (t - TAIL_T0) / (TAIL_T1 - TAIL_T0);
  const env = Math.min(1, smooth(u / 0.2), smooth((1 - u) / 0.3));
  return env * Math.sin(TAU * u);
}

// Blink lands after the celebration has settled.
const BLINK_AT = 4.05, BLINK_CLOSE = 0.055, BLINK_HOLD = 0.02, BLINK_OPEN = 0.085;
function blinkAmount(t) {
  const d = mod(t - BLINK_AT);
  if (d < BLINK_CLOSE) return smooth(d / BLINK_CLOSE);
  if (d < BLINK_CLOSE + BLINK_HOLD) return 1;
  const o = d - BLINK_CLOSE - BLINK_HOLD;
  if (o < BLINK_OPEN) return 1 - smooth(o / BLINK_OPEN);
  return 0;
}

// Shared head motion so ears and hair can lag exactly this.
function headDrive(t) {
  return {
    rot: (-0.45 * anticip(t) + 1.5 * nod(t) + 0.9 * recoil(t)) * DEG,
    ty: -1.2 * breath(t) + 3.0 * anticip(t) - 4.5 * bounce(t) + 2.6 * nod(t),
  };
}

function localAt(name, t) {
  switch (name) {
    case 'root':
      return localDelta({
        pivot: P('root'),
        tx: 2.2 * anticip(t) - 1.4 * recoil(t),
        ty: -2.5 * breath(t) - 5.0 * bounce(t) + 2.0 * anticip(t),
      });

    case 'torso': {
      const b = breath(t);
      return localDelta({
        pivot: P('torso'),
        // lean back into the shot, then absorb the kick
        rot: (-2.6 * anticip(t) + 1.1 * recoil(t)) * DEG,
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
      const bob = lagged((x) => headDrive(x).ty, t, 0.10);
      return localDelta({ pivot: P(name), rot: 0.9 * rel * sgn, ty: 0.7 * bob });
    }
    case 'hair': {
      const rel = lagged((x) => headDrive(x).rot, t, 0.065);
      const bob = lagged((x) => headDrive(x).ty, t, 0.08);
      return localDelta({ pivot: P('hair'), rot: 1.2 * rel, ty: 0.9 * bob });
    }

    case 'blink':
      // Partial close - the rigid monocle sits close to the eye. See NOTES.md.
      return localDelta({ pivot: P('blink'), sy: 1 - 0.42 * blinkAmount(t) });

    // --- cannon arm winds back then recoils; celebrating arm does a "yes!".
    // Whole-arm-dominant, feathered edges keep the cut seams soft.
    case 'armCanA':
      return localDelta({ pivot: P('armCanA'), rot: (-1.6 * anticip(t) + 2.6 * recoil(t)) * DEG });
    case 'armCanF':
      return localDelta({ pivot: P('armCanF'), rot: (-1.4 * anticip(t) + 2.2 * recoil(t)) * DEG });
    case 'armCanP':
      return localDelta({ pivot: P('armCanP'), rot: (-1.0 * anticip(t) + 2.0 * recoil(mod(t - 0.02))) * DEG });
    case 'cannon':
      return localDelta({ pivot: P('cannon'), rot: (-4.6 * anticip(t) + 5.0 * recoil(mod(t - 0.015))) * DEG });

    case 'armCelA':
      return localDelta({ pivot: P('armCelA'), rot: (2.0 * yes(t) - 1.2 * bounce(t)) * DEG });
    case 'armCelF':
      return localDelta({ pivot: P('armCelF'), rot: (2.6 * yes(mod(t - 0.04)) - 1.0 * bounce(t)) * DEG });
    case 'armCelP':
      return localDelta({ pivot: P('armCelP'), rot: (3.0 * yes(mod(t - 0.08)) - 0.8 * bounce(t)) * DEG });

    case 'tail1':
      return localDelta({ pivot: P('tail1'), rot: (2.6 * tailWave(t) + 3.2 * tailBoost(t)) * DEG });
    case 'tail2':
      return localDelta({
        pivot: P('tail2'),
        rot: (3.4 * tailWave(mod(t - 0.13)) + 4.2 * tailBoost(mod(t - 0.1))) * DEG,
      });

    case 'steth': {
      const rel = lagged(bounce, t, 0.09) + 0.5 * lagged(breath, t, 0.13) + 0.6 * lagged(recoil, t, 0.07);
      return localDelta({ pivot: P('steth'), rot: 1.4 * DEG * rel });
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
  x0: 188, x1: 1092, y0: 92, y1: 1142, coarse: 40,
  fineX: [[486, 588, 11], [440, 640, 20], [220, 420, 18], [880, 1020, 18]],
  fineY: [[374, 482, 11], [330, 500, 20], [108, 380, 20], [470, 760, 18]],
};

// Vector confetti (see confetti.js). MUZZLE there must match cannonMouth here.
const PARTICLES = confetti.build(32);

module.exports = {
  ANIM: 'Success_Celebration', GRID, LANDMARKS: L, LAYERS_FILE: 'celebrate_layers.json',
  BONES, BONE_INDEX, DUR, FPS, FRAMES, DEG,
  influence, worldDeltas, localAt,
  PARTICLES, particleAt: confetti.stateAt,
  breath, anticip, recoil, bounce, yes, nod, tailBoost, blinkAmount, headDrive,
};
