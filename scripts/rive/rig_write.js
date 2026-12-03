// Dr Vix "Idle_Write" rig: taking notes on a clipboard.
// Coordinates are source-image pixels (1024x1024, y down), which are also the
// artboard's coordinates (artboard origin 0,0).
//
// Landmarks measured against vix-writing.png (1024x1024, content bbox
// 252,50..859,935) using `node measure.js vix-writing.png`. To re-check bone
// placement visually: `RIG=./rig_write node measure.js vix-writing.png o.png`.
const { mul, localDelta, I } = require('./mat2d');
const { TAU, DEG, smooth, influence, piecewise } = require('./rigkit');

const DUR = 5.0;
const FPS = 60;
const FRAMES = Math.round(DUR * FPS);   // 300

// ---------------------------------------------------------------- LANDMARKS
const L = {
  root:      [505, 830],   // pelvis
  ground:    [500, 890],   // static foot/shadow anchor
  torso:     [505, 800],   // waist pivot (breathing expands from here)
  head:      [500, 480],   // neck pivot, where the head meets the ruff
  earL:      [395, 265],
  earLTip:   [345, 70],
  earR:      [680, 270],
  earRTip:   [765, 85],
  hair:      [528, 205],
  hairTop:   [528, 152],
  eye:       [423, 345],   // open eye centre (the winked eye is never touched)
  eyeA: 38, eyeB: 42,      // eye semi-axes
  tail1:     [700, 770],
  tail2:     [785, 650],
  tailTip:   [835, 555],
  steth:     [500, 515],   // where the tubing leaves the neck
  stethBell: [540, 592],
  clipA:     [300, 775],   // clipboard long axis, lower-left ...
  clipB:     [455, 665],   // ... to upper-right
  clipAnchor:[430, 690],   // pivot for its small press reaction
  armWriteA: [400, 540],   // writing shoulder
  armWriteB: [350, 575],   // elbow
  armWriteC: [310, 592],   // wrist
  penTop:    [332, 487],
  penTip:    [385, 625],
  pen:       [358, 556],   // mid-pen
  armSuppA:  [630, 640],   // supporting shoulder
  armSuppB:  [548, 700],   // supporting paw
};

// Writing direction: along the page's ruled lines. The board is tilted with its
// right side higher, so the pen travels slightly up-and-to-the-right.
const WRITE_DIR = (() => {
  const dx = 1, dy = -0.155;
  const n = Math.hypot(dx, dy);
  return [dx / n, dy / n];
})();

// ---------------------------------------------------------------- skeleton
const BONES = [
  { name: 'root', pivot: L.root, parent: null,
    shape: { t: 'capsule', a: [505, 900], b: [505, 480], r: 300 }, base: 0.08 },

  // Static anchor: feet and their contact shadow stay planted while the body
  // shifts weight above them.
  { name: 'ground', pivot: L.ground, parent: null, gain: 2.4,
    shape: { t: 'capsule', a: [340, 892], b: [680, 892], r: 150 },
    masks: [{ axis: 'y', from: 822, to: 878 }] },

  { name: 'torso', pivot: L.torso, parent: 'root',
    shape: { t: 'capsule', a: [505, 812], b: [505, 520], r: 215 },
    masks: [{ axis: 'y', from: 448, to: 536 }] },

  { name: 'head', pivot: L.head, parent: 'torso',
    shape: { t: 'capsule', a: [500, 472], b: [530, 250], r: 225 },
    masks: [{ axis: 'y', from: 556, to: 478 }] },

  { name: 'earL', pivot: L.earL, parent: 'head',
    shape: { t: 'capsule', a: L.earL, b: L.earLTip, r: 78 } },
  { name: 'earR', pivot: L.earR, parent: 'head',
    shape: { t: 'capsule', a: L.earR, b: L.earRTip, r: 78 } },
  { name: 'hair', pivot: L.hair, parent: 'head',
    shape: { t: 'disc', c: L.hairTop, r: 62 } },

  // Same treatment as the wave rig: tight, high-gain, sharp-tailed so the
  // monocle ring stays rigid. See NOTES_WRITE.md for why the blink is partial.
  { name: 'blink', pivot: L.eye, parent: 'head', gain: 9, pow: 3,
    shape: { t: 'ellipse', c: L.eye, a: L.eyeA, b: L.eyeB, r: 22 } },

  // --- writing chain: shoulder leads, elbow flexes, wrist does the strokes.
  // Masked off the ruff/face above so the arm never drags the chest fur.
  // Writing arm: three RIGID cutout layers; the paw layer carries the pen.
  { name: 'armWrite', pivot: L.armWriteA, parent: 'torso', layer: true },
  { name: 'armFore', pivot: L.armWriteB, parent: 'armWrite', layer: true },
  { name: 'armPaw', pivot: L.armWriteC, parent: 'armFore', layer: true },

  // --- clipboard and the paw supporting it
  { name: 'clipboard', pivot: L.clipAnchor, parent: 'torso',
    shape: { t: 'capsule', a: L.clipA, b: L.clipB, r: 120, core: 48 },
    masks: [{ axis: 'y', from: 606, to: 648 }] },
  { name: 'armSupp', pivot: L.armSuppA, parent: 'torso',
    shape: { t: 'capsule', a: L.armSuppA, b: L.armSuppB, r: 74 } },

  { name: 'tail1', pivot: L.tail1, parent: 'root',
    shape: { t: 'capsule', a: L.tail1, b: L.tail2, r: 100 },
    masks: [{ axis: 'x', from: 636, to: 706 }] },
  { name: 'tail2', pivot: L.tail2, parent: 'tail1',
    shape: { t: 'capsule', a: L.tail2, b: L.tailTip, r: 92 } },

  { name: 'steth', pivot: L.steth, parent: 'torso',
    shape: { t: 'capsule', a: [470, 522], b: L.stethBell, r: 82 },
    masks: [{ axis: 'y', from: 494, to: 534 }] },
];

const BONE_INDEX = new Map(BONES.map((b, i) => [b.name, i]));
const P = (n) => BONES[BONE_INDEX.get(n)].pivot;

// ---------------------------------------------------------------- motion model
const mod = (t) => ((t % DUR) + DUR) % DUR;
const lagged = (f, t, Lg) => f(mod(t - Lg)) - f(t);

const BREATH_PERIOD = 2.5;   // 2 breaths per loop
const SWAY_PERIOD = 5.0;     // 1 weight shift per loop
const TAIL_PERIOD = 2.5;     // 2 swishes per loop

const breath = (t) => 0.5 - 0.5 * Math.cos(TAU * t / BREATH_PERIOD);
const sway = (t) => Math.sin(TAU * t / SWAY_PERIOD);
const tailWave = (t) => Math.sin(TAU * t / TAIL_PERIOD);

// --- writing choreography -------------------------------------------------
// Phases across the 5 s loop. The pen advances along the line while writing,
// holds during pauses, and shifts back on a reposition. The final move back to
// zero is itself a reposition (pen lifts slightly and returns to the left),
// so the loop point reads as "starting a new line" rather than a snap.
//
//   0.00-0.30  settle into the pose
//   0.30-1.15  four short strokes
//   1.15-1.45  small pause (reviewing)
//   1.45-2.35  four more strokes
//   2.35-2.60  tiny reposition
//   2.60-3.55  four strokes
//   3.55-3.95  brief pause (nod + blink land here)
//   3.95-4.55  three strokes
//   4.55-5.00  lift and return to the start of the line
const linePos = piecewise([
  [0.00, 0], [0.30, 0],
  [1.15, 6.0], [1.45, 6.0],
  [2.35, 12.0], [2.60, 2.0],
  [3.55, 8.0], [3.95, 8.0],
  [4.55, 13.0], [5.00, 0],
]);

// Pen lift off the paper: only ever ~1.5 px, so the tip stays close to the page.
const penLift = piecewise([
  [0.00, 0], [2.36, 0], [2.44, 1.0], [2.56, 0],
  [4.56, 0], [4.70, 1.0], [4.92, 0], [5.00, 0],
]);

// Stroke windows: [start, end, number of strokes, amplitude scale]
const STROKES = [
  [0.30, 1.15, 4, 1.00],
  [1.45, 2.35, 4, 0.88],
  [2.60, 3.55, 4, 1.05],
  [3.95, 4.55, 3, 0.92],
];
// Short back-and-forth strokes. Each window starts and ends at zero, and the
// envelope softens the first/last stroke so the rhythm never reads mechanical.
function stroke(t) {
  for (const [t0, t1, n, amp] of STROKES) {
    if (t <= t0 || t >= t1) continue;
    const u = (t - t0) / (t1 - t0);
    const env = Math.min(1, smooth(u / 0.12), smooth((1 - u) / 0.12));
    return amp * env * Math.sin(TAU * n * u);
  }
  return 0;
}
// Second harmonic: the small vertical component that turns a back-and-forth
// into something that looks like forming letters.
function strokeY(t) {
  for (const [t0, t1, n, amp] of STROKES) {
    if (t <= t0 || t >= t1) continue;
    const u = (t - t0) / (t1 - t0);
    const env = Math.min(1, smooth(u / 0.12), smooth((1 - u) / 0.12));
    return amp * env * Math.sin(2 * TAU * n * u + 0.9);
  }
  return 0;
}

// --- head: a slight downward attention tilt while writing, plus small nods
// during the pauses, as if reviewing what was just written.
const attention = piecewise([
  [0.00, 0], [0.35, 1.0], [4.60, 1.0], [5.00, 0],
]);
// Two nods, both landing inside pauses. A single smooth lobe: chin dips and
// returns to neutral, so it reads as "checking what I just wrote".
const NODS = [[1.22, 0.26, 1.00], [3.64, 0.29, 0.85]];   // centre, half-width, amp
function nod(t) {
  let v = 0;
  for (const [c, h, amp] of NODS) {
    const u = (t - (c - h)) / (2 * h);
    if (u > 0 && u < 1) v += amp * Math.sin(Math.PI * u);
  }
  return v;
}

// --- blink: one quick blink, placed in the second pause alongside the nod
const BLINK_AT = 3.62, BLINK_CLOSE = 0.055, BLINK_HOLD = 0.02, BLINK_OPEN = 0.085;
function blinkAmount(t) {
  const d = mod(t - BLINK_AT);
  if (d < BLINK_CLOSE) return smooth(d / BLINK_CLOSE);
  if (d < BLINK_CLOSE + BLINK_HOLD) return 1;
  const o = d - BLINK_CLOSE - BLINK_HOLD;
  if (o < BLINK_OPEN) return 1 - smooth(o / BLINK_OPEN);
  return 0;
}

// The head's own motion, shared so the ears and hair can lag exactly this.
// A nod is mostly a chin dip (translation) with only a little rotation - that
// reads as a nod for a near-front-facing head regardless of rotation sign, and
// keeps total head rotation inside the 2-3 deg the brief allows.
// NOTE: negative rotation tilts toward the clipboard (down-left). Confirm the
// sign visually once the artwork is in place.
function headDrive(t) {
  return {
    rot: -(0.9 * attention(t) + 0.9 * nod(t)) * DEG,
    ty: -1.1 * breath(t) + 0.8 * attention(t) + 2.2 * nod(t),
  };
}

// Pen travel along the writing direction, in px.
// The stroke is mostly TRAVEL along the line, not a rocking pen: the three
// arm segments' translation shares sum to 1, so this is the tip's actual reach.
const penTravel = (t) => {
  const along = linePos(t) + 9.0 * stroke(t);
  return [WRITE_DIR[0] * along, WRITE_DIR[1] * along];
};

function localAt(name, t) {
  switch (name) {
    case 'root':
      // very slight weight shift + the vertical lift of breathing
      return localDelta({ pivot: P('root'), tx: 1.8 * sway(t), ty: -2.5 * breath(t) });

    case 'torso': {
      const b = breath(t);
      return localDelta({
        pivot: P('torso'), rot: 0.45 * DEG * sway(t),
        sx: 1 + 0.010 * b, sy: 1 + 0.015 * b,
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
      return localDelta({ pivot: P(name), rot: 0.85 * rel * sgn, ty: 0.7 * bob });
    }

    case 'hair': {
      const rel = lagged((x) => headDrive(x).rot, t, 0.065);
      const bob = lagged((x) => headDrive(x).ty, t, 0.08);
      return localDelta({ pivot: P('hair'), rot: 1.15 * rel, ty: 0.9 * bob });
    }

    case 'blink':
      return localDelta({ pivot: P('blink'), sy: 1 - 0.42 * blinkAmount(t) });

    // --- writing. Small controlled strokes; the paw+pen travel along the line.
    // Motion is small (a few px) so the cut seams barely move.
    case 'armWrite': {
      const [tx, ty] = penTravel(t);
      return localDelta({ pivot: P('armWrite'), tx: tx * 0.30, ty: ty * 0.30 - 0.5 * penLift(t) });
    }
    case 'armFore': {
      const [tx, ty] = penTravel(t);
      return localDelta({
        pivot: P('armFore'), rot: (0.5 * stroke(t)) * DEG,
        tx: tx * 0.34, ty: ty * 0.34 - 0.6 * penLift(t),
      });
    }
    case 'armPaw': {
      const [tx, ty] = penTravel(t);
      return localDelta({
        pivot: P('armPaw'), rot: (0.9 * stroke(t) + 0.8 * strokeY(t)) * DEG,
        tx: tx * 0.36, ty: ty * 0.36 - 0.9 * penLift(t) + 0.9 * strokeY(t),
      });
    }
    case 'clipboard': {
      const press = lagged(stroke, t, 0.045);
      return localDelta({ pivot: P('clipboard'), rot: 0.22 * DEG * press, ty: 0.35 * press });
    }
    case 'armSupp': {
      const press = lagged(stroke, t, 0.055);
      return localDelta({ pivot: P('armSupp'), rot: 0.30 * DEG * press });
    }

    case 'tail1':
      return localDelta({ pivot: P('tail1'), rot: 2.8 * DEG * tailWave(t) });
    case 'tail2':
      return localDelta({ pivot: P('tail2'), rot: 3.6 * DEG * tailWave(mod(t - 0.13)) });

    case 'steth': {
      const rel = lagged(sway, t, 0.16) + 0.6 * lagged(breath, t, 0.12);
      return localDelta({ pivot: P('steth'), rot: 1.5 * DEG * rel });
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

// Mesh grid. Refined over the eye (blink), and over the writing hand, pen and
// clipboard edge, where the deformation detail actually lands.
const GRID = {
  x0: 228, x1: 884, y0: 28, y1: 958, coarse: 34,
  fineX: [[382, 468, 9], [348, 500, 17], [250, 420, 15]],
  fineY: [[300, 392, 9], [266, 400, 17], [478, 700, 15]],
};

module.exports = {
  ANIM: 'Idle_Write', GRID, LANDMARKS: L, WRITE_DIR, LAYERS_FILE: 'write_layers.json',
  BONES, BONE_INDEX, DUR, FPS, FRAMES, DEG,
  influence, worldDeltas, localAt,
  breath, sway, stroke, strokeY, linePos, penLift, nod, attention, blinkAmount, headDrive,
  STROKES,
};
