// Dr Vix "Try_Again" rig: "Hmm... not quite." Disappointed but supportive.
// Coordinates are source-image pixels (1254x1254, y down) = artboard coords.
// Landmarks measured with `node measure.js vix-tryagain.png`.
//
// Two things set this pose apart from the others:
//  - both eyes are open (sad, no wink), so BOTH blink;
//  - the "?" must stay still while the glass searches, so the glass's inspection
//    motion is a rotation about the LENS CENTRE (where the ? sits).
const { mul, localDelta, I } = require('./mat2d');
const { TAU, DEG, smooth, influence, piecewise } = require('./rigkit');

const DUR = 5.0;
const FPS = 60;
const FRAMES = Math.round(DUR * FPS);   // 300

// ---------------------------------------------------------------- LANDMARKS
const L = {
  root:   [600, 985], ground: [618, 1132],
  torso:  [600, 800],
  head:   [606, 648],
  earL:   [432, 248], earLTip: [360, 94],
  earR:   [782, 254], earRTip: [905, 122],
  hair:   [620, 196], hairTop: [626, 172],
  eyeL:   [466, 470], eyeLA: 44, eyeLB: 50,   // under the monocle ring
  eyeR:   [706, 472], eyeRA: 48, eyeRB: 54,
  magLens: [302, 548],   // the "?" sits here - inspection rotates about this
  magGrip: [380, 696],
  magTip:  [410, 802],
  magArmA: [502, 690],
  hmm:    [258, 342],
  armR:   [744, 732], armRPaw: [792, 918],
  tail1:  [846, 816], tail2: [948, 792], tailTip: [1018, 758],
  steth:  [600, 660], stethBell: [472, 802],
};

// ---------------------------------------------------------------- skeleton
const BONES = [
  { name: 'root', pivot: L.root, parent: null,
    shape: { t: 'capsule', a: [600, 1070], b: [600, 620], r: 340 }, base: 0.08 },

  { name: 'ground', pivot: L.ground, parent: null, gain: 2.4,
    shape: { t: 'capsule', a: [460, 1132], b: [800, 1132], r: 165 },
    masks: [{ axis: 'y', from: 1058, to: 1116 }] },

  { name: 'torso', pivot: L.torso, parent: 'root',
    shape: { t: 'capsule', a: [600, 900], b: [600, 600], r: 240 },
    masks: [{ axis: 'y', from: 604, to: 692 }] },

  { name: 'head', pivot: L.head, parent: 'torso',
    shape: { t: 'capsule', a: [606, 640], b: [640, 300], r: 275 },
    masks: [{ axis: 'y', from: 690, to: 606 }] },

  { name: 'earL', pivot: L.earL, parent: 'head',
    shape: { t: 'capsule', a: L.earL, b: L.earLTip, r: 92 } },
  { name: 'earR', pivot: L.earR, parent: 'head',
    shape: { t: 'capsule', a: L.earR, b: L.earRTip, r: 92 } },
  { name: 'hair', pivot: L.hair, parent: 'head',
    shape: { t: 'disc', c: L.hairTop, r: 78 } },

  // Both eyes. The left sits inside the monocle ring, so it gets the tight,
  // high-gain, sharp-tailed treatment that keeps the rigid ring from deforming.
  { name: 'blinkL', pivot: L.eyeL, parent: 'head', gain: 9, pow: 3,
    shape: { t: 'ellipse', c: L.eyeL, a: L.eyeLA, b: L.eyeLB, r: 22 } },
  // The right eye has no ring around it, so it can close a little further.
  { name: 'blinkR', pivot: L.eyeR, parent: 'head', gain: 7, pow: 2.4,
    shape: { t: 'ellipse', c: L.eyeR, a: L.eyeRA, b: L.eyeRB, r: 30 } },

  // --- arm + glass as RIGID cutout layers. The glass layer (lens disc + handle)
  // pivots at the lens centre, so the searching rotation leaves the "?" in place.
  { name: 'magArm', pivot: L.magArmA, parent: 'torso', layer: true },
  { name: 'magPaw', pivot: L.magGrip, parent: 'magArm', layer: true },
  { name: 'magGlass', pivot: L.magLens, parent: 'magPaw', layer: true },

  // thought squiggles: ride the (barely-moving) torso, staying calm and legible
  { name: 'hmm', pivot: L.hmm, parent: 'torso',
    shape: { t: 'disc', c: L.hmm, r: 96 },
    masks: [{ axis: 'x', from: 360, to: 320 }] },

  // --- the other arm, hanging
  { name: 'armR', pivot: L.armR, parent: 'torso',
    shape: { t: 'capsule', a: L.armR, b: L.armRPaw, r: 84 },
    masks: [{ axis: 'x', from: 686, to: 722 }] },

  { name: 'tail1', pivot: L.tail1, parent: 'root',
    shape: { t: 'capsule', a: L.tail1, b: L.tail2, r: 108 },
    masks: [{ axis: 'x', from: 780, to: 846 }] },
  { name: 'tail2', pivot: L.tail2, parent: 'tail1',
    shape: { t: 'capsule', a: L.tail2, b: L.tailTip, r: 100 } },

  { name: 'steth', pivot: L.steth, parent: 'torso',
    shape: { t: 'capsule', a: [606, 664], b: L.stethBell, r: 86 },
    masks: [{ axis: 'y', from: 640, to: 684 }] },
];

const BONE_INDEX = new Map(BONES.map((b, i) => [b.name, i]));
const P = (n) => BONES[BONE_INDEX.get(n)].pivot;

// ---------------------------------------------------------------- motion
const mod = (t) => ((t % DUR) + DUR) % DUR;
const lagged = (f, t, Lg) => f(mod(t - Lg)) - f(t);
const win = (t, t0, t1) => {
  if (t <= t0 || t >= t1) return 0;
  const u = (t - t0) / (t1 - t0);
  return Math.min(1, smooth(u / 0.22), smooth((1 - u) / 0.24));
};

// Slow and calm: one long breath and one slow tail sway per loop.
const BREATH_PERIOD = 5.0;
const breath = (t) => 0.5 - 0.5 * Math.cos(TAU * t / BREATH_PERIOD);
const tailIdle = (t) => Math.sin(TAU * t / 5.0);

// The sad "sigh": a posture that deepens, holds through the searching and the
// shake, then releases back to the base pose. Smoothstep knots => seamless.
const sigh = piecewise([
  [0.00, 0], [0.75, 0], [1.55, 1], [3.95, 1], [4.60, 0], [5.00, 0],
]);

// Slow left-right inspection while searching (1.55-3.10 s), ~1.5 gentle sweeps.
function search(t) {
  const w = win(t, 1.55, 3.10);
  if (!w) return 0;
  const u = (t - 1.55) / (3.10 - 1.55);
  return w * Math.sin(TAU * 1.5 * u);
}

// One tiny "not quite" head shake (3.15-4.30 s): left, right, back to centre.
function shake(t) {
  const w = win(t, 3.15, 4.30);
  if (!w) return 0;
  const u = (t - 3.15) / (4.30 - 3.15);
  return w * Math.sin(TAU * 1.5 * u);
}

// Tail is quieter during the searching stretch.
const tailDamp = (t) => 1 - 0.6 * win(t, 1.5, 3.4);

// One slow, thoughtful blink of BOTH eyes - longer close/open than the snappy
// blinks in the other poses, so it reads as pensive rather than sleepy.
const BLINK_AT = 2.35, BLINK_CLOSE = 0.14, BLINK_HOLD = 0.05, BLINK_OPEN = 0.20;
function blinkAmount(t) {
  const d = mod(t - BLINK_AT);
  if (d < BLINK_CLOSE) return smooth(d / BLINK_CLOSE);
  if (d < BLINK_CLOSE + BLINK_HOLD) return 1;
  const o = d - BLINK_CLOSE - BLINK_HOLD;
  if (o < BLINK_OPEN) return 1 - smooth(o / BLINK_OPEN);
  return 0;
}

// Shared head motion so the ears and hair can lag exactly this.
// Sigh lowers and tilts the head down; search and shake add small yaw.
function headDrive(t) {
  const s = sigh(t);
  return {
    rot: (-1.1 * s + 1.3 * search(t) + 3.0 * shake(t)) * DEG,
    ty: -1.6 * breath(t) + 7.0 * s,     // lower the head on the sigh
  };
}

function localAt(name, t) {
  const s = sigh(t);
  switch (name) {
    case 'root':
      return localDelta({
        pivot: P('root'),
        tx: 1.2 * tailIdle(t),
        ty: -2.0 * breath(t) + 3.0 * s,   // shoulders settle a touch on the sigh
      });

    case 'torso': {
      const b = breath(t);
      return localDelta({
        pivot: P('torso'),
        rot: 2.0 * s * DEG,               // lean forward ~2 deg into the sigh
        sx: 1 + 0.010 * b, sy: 1 + 0.018 * b,
      });
    }

    case 'head': {
      const h = headDrive(t);
      return localDelta({ pivot: P('head'), rot: h.rot, ty: h.ty });
    }

    case 'earL': case 'earR': {
      const sgn = name === 'earL' ? 1 : -1;
      // ears tilt back on the sigh (mirrored), plus delayed follow-through
      const rel = lagged((x) => headDrive(x).rot, t, 0.095);
      const bob = lagged((x) => headDrive(x).ty, t, 0.11);
      return localDelta({
        pivot: P(name),
        rot: (0.7 * rel + 1.7 * DEG * s) * sgn,
        ty: 0.7 * bob,
      });
    }
    case 'hair': {
      const rel = lagged((x) => headDrive(x).rot, t, 0.07);
      const bob = lagged((x) => headDrive(x).ty, t, 0.09);
      return localDelta({ pivot: P('hair'), rot: 1.2 * rel, ty: 0.9 * bob });
    }

    case 'blinkL':
      // partial (monocle ring nearby) - already a half-lidded sad eye
      return localDelta({ pivot: P('blinkL'), sy: 1 - 0.44 * blinkAmount(t) });
    case 'blinkR':
      // no ring here, so a fuller close reads as a proper thoughtful blink
      return localDelta({ pivot: P('blinkR'), sy: 1 - 0.72 * blinkAmount(t) });

    // --- magnifier: the sigh lowers it, then it searches left-right. The glass
    // rotates about the lens centre so the "?" stays put. Feathered, small motion.
    case 'magArm':
      return localDelta({ pivot: P('magArm'), rot: (2.0 * s + 0.6 * search(t)) * DEG });
    case 'magPaw':
      return localDelta({ pivot: P('magPaw'), rot: (1.0 * s + 1.2 * search(mod(t - 0.03))) * DEG });
    case 'magGlass':
      return localDelta({ pivot: P('magGlass'), rot: (2.2 * search(mod(t - 0.05)) + 0.8 * shake(t)) * DEG });

    case 'hmm':
      return I;   // thought lines stay calm

    case 'armR':
      return localDelta({ pivot: P('armR'), rot: (1.0 * s + 0.4 * tailIdle(t)) * DEG });

    case 'tail1':
      return localDelta({ pivot: P('tail1'), rot: 1.8 * DEG * tailIdle(t) * tailDamp(t) });
    case 'tail2':
      return localDelta({ pivot: P('tail2'), rot: 2.6 * DEG * tailIdle(mod(t - 0.16)) * tailDamp(t) });

    case 'steth': {
      const rel = 0.6 * lagged(breath, t, 0.14)
        + 0.7 * lagged((x) => headDrive(x).ty, t, 0.10) * 0.1
        + 0.6 * lagged(sigh, t, 0.10);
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
  x0: 190, x1: 1060, y0: 78, y1: 1200, coarse: 40,
  fineX: [[430, 740, 12], [200, 430, 18], [640, 760, 16]],
  fineY: [[430, 600, 12], [300, 620, 18], [100, 300, 20]],
};

module.exports = {
  ANIM: 'Try_Again', GRID, LANDMARKS: L, LAYERS_FILE: 'tryagain_layers.json',
  BONES, BONE_INDEX, DUR, FPS, FRAMES, DEG,
  influence, worldDeltas, localAt,
  breath, sigh, search, shake, blinkAmount, headDrive,
};
