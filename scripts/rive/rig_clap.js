// Dr Vix "Success_Clap" rig: proudly applauding the user.
// Coordinates are source-image pixels (1254x1254, y down) = artboard coords.
// Landmarks measured with `node measure.js vix-clap.png`.
//
// The paws are pressed palm-to-palm at rest (that's how the art is drawn), so
// the clap is authored as an OPEN-then-CLOSE about the wrist hinge: the hands
// part between beats and return exactly to the drawn contact pose, never past
// it (no interpenetration). The "compression / overshoot" at contact is a brief
// squash + rebound of the hands, not more translation.
const { mul, localDelta, I } = require('./mat2d');
const { TAU, DEG, smooth, influence, piecewise } = require('./rigkit');
const sparkles = require('./sparkles');

const DUR = 5.0;
const FPS = 60;
const FRAMES = Math.round(DUR * FPS);   // 300

// ---------------------------------------------------------------- LANDMARKS
const L = {
  root:  [575, 942], ground: [582, 1168],
  torso: [575, 782],
  head:  [590, 548],
  earL:  [472, 234], earLTip: [430, 90],
  earR:  [800, 242], earRTip: [922, 180],
  hair:  [642, 180], hairTop: [648, 152],
  eye:   [500, 404], eyeA: 52, eyeB: 56,   // open eye (right eye winks - untouched)
  clapShoulder: [536, 744],
  clapHinge:    [452, 676],   // heel of the clasped palms - the clap hinge
  handTip:      [340, 560],
  pstars: [222, 500],         // painted stars/burst centroid
  tail1: [818, 714], tail2: [905, 852], tailTip: [956, 992],
  steth: [578, 602], stethBell: [492, 792],
};

// ---------------------------------------------------------------- skeleton
const BONES = [
  { name: 'root', pivot: L.root, parent: null,
    shape: { t: 'capsule', a: [575, 1030], b: [575, 600], r: 330 }, base: 0.08 },

  { name: 'ground', pivot: L.ground, parent: null, gain: 2.4,
    shape: { t: 'capsule', a: [430, 1168], b: [760, 1168], r: 165 },
    masks: [{ axis: 'y', from: 1096, to: 1152 }] },

  { name: 'torso', pivot: L.torso, parent: 'root',
    shape: { t: 'capsule', a: [575, 880], b: [575, 600], r: 235 },
    masks: [{ axis: 'y', from: 604, to: 690 }] },

  { name: 'head', pivot: L.head, parent: 'torso',
    shape: { t: 'capsule', a: [590, 540], b: [630, 250], r: 268 },
    masks: [{ axis: 'y', from: 604, to: 520 }] },

  { name: 'earL', pivot: L.earL, parent: 'head',
    shape: { t: 'capsule', a: L.earL, b: L.earLTip, r: 90 } },
  { name: 'earR', pivot: L.earR, parent: 'head',
    shape: { t: 'capsule', a: L.earR, b: L.earRTip, r: 90 } },
  { name: 'hair', pivot: L.hair, parent: 'head',
    shape: { t: 'disc', c: L.hairTop, r: 76 } },

  { name: 'blink', pivot: L.eye, parent: 'head', gain: 9, pow: 3,
    shape: { t: 'ellipse', c: L.eye, a: L.eyeA, b: L.eyeB, r: 24 } },

  // --- clapping arm + TWO hands as rigid cutout layers. The clasped paws are
  // split down their natural seam into a front and back hand, each hinged at the
  // wrist, so they genuinely open and clap shut on each beat.
  { name: 'clapArm', pivot: L.clapShoulder, parent: 'torso', layer: true },
  { name: 'handFront', pivot: L.clapHinge, parent: 'clapArm', layer: true },
  { name: 'handBack', pivot: L.clapHinge, parent: 'clapArm', layer: true },

  // painted stars/burst: pulse on each clap; ride the (calm) torso
  { name: 'pstars', pivot: L.pstars, parent: 'torso',
    shape: { t: 'disc', c: L.pstars, r: 150 },
    masks: [{ axis: 'x', from: 340, to: 300 }] },

  { name: 'tail1', pivot: L.tail1, parent: 'root',
    shape: { t: 'capsule', a: L.tail1, b: L.tail2, r: 110 },
    masks: [{ axis: 'x', from: 752, to: 818 }] },
  { name: 'tail2', pivot: L.tail2, parent: 'tail1',
    shape: { t: 'capsule', a: L.tail2, b: L.tailTip, r: 102 } },

  { name: 'steth', pivot: L.steth, parent: 'torso',
    shape: { t: 'capsule', a: [584, 606], b: L.stethBell, r: 84 },
    masks: [{ axis: 'y', from: 606, to: 650 }] },
];

const BONE_INDEX = new Map(BONES.map((b, i) => [b.name, i]));
const P = (n) => BONES[BONE_INDEX.get(n)].pivot;

// ---------------------------------------------------------------- motion
const mod = (t) => ((t % DUR) + DUR) % DUR;
const lagged = (f, t, Lg) => f(mod(t - Lg)) - f(t);

const BREATH_PERIOD = 2.5;
const breath = (t) => 0.5 - 0.5 * Math.cos(TAU * t / BREATH_PERIOD);
const tailIdle = (t) => Math.sin(TAU * t / 2.5);   // 2 gentle sways per loop

// --- clap rhythm. Four gentle claps. `clapDraw` is 0 at each contact (hands
// together, exactly the drawn pose) and 1 when drawn apart between beats. The
// cosine sits at 0 with zero velocity at both window ends, so it joins the idle
// seamlessly. Contacts fall at t = 1.5, 2.5, 3.5, 4.5 s.
const CLAP_T0 = 0.5, CLAP_T1 = 4.5, CLAPS = 4;
const CONTACTS = [1.5, 2.5, 3.5, 4.5];
function clapDraw(t) {
  if (t <= CLAP_T0 || t >= CLAP_T1) return 0;
  const u = (t - CLAP_T0) / (CLAP_T1 - CLAP_T0);
  return 0.5 - 0.5 * Math.cos(TAU * CLAPS * u);
}

// A short pulse centred on each contact (for the impact effects).
function atContacts(t, up, life, fn) {
  let v = 0;
  for (const tc of CONTACTS) {
    const d = t - tc;
    if (d > -0.02 && d < life) v += fn(d, up, life);
    // also catch the pre-window wrap for a contact near the seam (none here)
  }
  return v;
}
// impact bump: quick up, settle back
const impact = (d, up, life) =>
  d < up ? smooth(d / up) : 1 - smooth((d - up) / (life - up));

const bounce = (t) => atContacts(t, 0.07, 0.42, impact);       // body/head bounce
const compress = (t) => atContacts(t, 0.05, 0.30, impact);     // hand squash
const starPop = (t) => atContacts(t, 0.09, 0.44, impact);      // painted-star pulse

// Tail wags a touch happier during the applause.
const tailBoost = (t) => 0.6 * clapDraw(t);

// One natural blink, placed between claps.
const BLINK_AT = 2.05, BLINK_CLOSE = 0.06, BLINK_HOLD = 0.02, BLINK_OPEN = 0.09;
function blinkAmount(t) {
  const d = mod(t - BLINK_AT);
  if (d < BLINK_CLOSE) return smooth(d / BLINK_CLOSE);
  if (d < BLINK_CLOSE + BLINK_HOLD) return 1;
  const o = d - BLINK_CLOSE - BLINK_HOLD;
  if (o < BLINK_OPEN) return 1 - smooth(o / BLINK_OPEN);
  return 0;
}

// Head reacts to every clap: small bounce up + tiny nod. Shared so ears/hair lag.
function headDrive(t) {
  return {
    rot: (1.4 * bounce(t) - 0.6 * clapDraw(t)) * DEG,
    ty: -1.2 * breath(t) - 3.2 * bounce(t),
  };
}

function localAt(name, t) {
  switch (name) {
    case 'root':
      return localDelta({
        pivot: P('root'),
        tx: 1.0 * tailIdle(t),
        ty: -2.2 * breath(t) - 4.0 * bounce(t),   // joyful bounce on each clap
      });

    case 'torso': {
      const b = breath(t);
      return localDelta({
        pivot: P('torso'),
        rot: (0.7 * clapDraw(t)) * DEG,            // shifts with the arm draw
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

    // --- the real clap. `clapDraw` is 0 at each contact (hands together, exactly
    // as drawn) and 1 when drawn apart. The two hands rotate opposite ways about
    // the shared wrist hinge, so they part and clap shut. Small compression squash
    // at contact for the soft impact.
    case 'clapArm':
      // the whole clap rides up a touch on each contact bounce
      return localDelta({ pivot: P('clapArm'), rot: 1.2 * DEG * clapDraw(t) });
    case 'handFront': {
      const open = 11.0 * clapDraw(mod(t - 0.01));
      const sx = 1 - 0.06 * compress(t);
      return localDelta({ pivot: P('handFront'), rot: -open * DEG, sx });
    }
    case 'handBack': {
      const open = 11.0 * clapDraw(mod(t - 0.01));
      const sx = 1 - 0.06 * compress(t);
      return localDelta({ pivot: P('handBack'), rot: open * DEG, sx });
    }

    case 'pstars': {
      // the painted burst pulses with each clap
      const s = 1 + 0.16 * starPop(t);
      return localDelta({ pivot: P('pstars'), sx: s, sy: s });
    }

    case 'tail1':
      return localDelta({ pivot: P('tail1'), rot: (2.4 * tailIdle(t) + 2.4 * tailBoost(t)) * DEG });
    case 'tail2':
      return localDelta({ pivot: P('tail2'), rot: (3.2 * tailIdle(mod(t - 0.14)) + 3.2 * tailBoost(mod(t - 0.1))) * DEG });

    case 'steth': {
      const rel = lagged(bounce, t, 0.08) + 0.5 * lagged(breath, t, 0.13)
        + 0.5 * lagged(clapDraw, t, 0.07);
      return localDelta({ pivot: P('steth'), rot: 2.2 * DEG * rel });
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
  x0: 118, x1: 1082, y0: 66, y1: 1180, coarse: 40,
  fineX: [[440, 560, 12], [300, 500, 18], [120, 340, 20]],
  fineY: [[372, 480, 12], [320, 520, 18], [520, 720, 16]],
};

// Vector star sparkles near the paws, popping on each clap.
const PARTICLES = sparkles.build([320, 540], CONTACTS, 3);

module.exports = {
  ANIM: 'Success_Clap', GRID, LANDMARKS: L, LAYERS_FILE: 'clap_layers.json',
  BONES, BONE_INDEX, DUR, FPS, FRAMES, DEG,
  influence, worldDeltas, localAt,
  PARTICLES, particleAt: sparkles.stateAt,
  breath, clapDraw, bounce, starPop, blinkAmount, headDrive, CONTACTS,
};
