// Vector confetti for Success_Celebration.
//
// Particles are real Rive shapes (rectangle / rounded ribbon / ellipse), not
// pixels from the artwork - the painted confetti is stripped out by
// extract_confetti.py and replaced by these so each piece can move on its own.
//
// Every particle's state is a pure function of time, and it returns to its
// spawn point (fully transparent) before the loop closes, so the seam is exact.
const { smooth, clamp01 } = require('./rigkit');

// Deterministic PRNG - builds must be reproducible.
function rng(seed) {
  let s = seed >>> 0;
  return () => {
    s = (s * 1664525 + 1013904223) >>> 0;
    return s / 4294967296;
  };
}

// Colours sampled from the original artwork's own confetti (extract_confetti.py
// reports these; kept in sync here so the vector pieces match the illustration).
const COLORS = [
  '#30A8D8', '#F07800', '#D83078', '#D8A830', '#F0D830', '#A848A8',
  '#30C0C0', '#D84878', '#78A830', '#F0C000', '#A830A8', '#F0D848',
];

const KINDS = ['strip', 'ribbon', 'circle'];

// Cannon muzzle in artboard pixels, and the direction it fires.
// Must match rig_celebrate.js LANDMARKS.cannonMouth (pieces spawn just past it).
const MUZZLE = [248, 486];
// Aimed up and across rather than straight along the cone: the muzzle sits far
// to the left, so firing over the character is what spreads the burst across
// the frame and lets pieces rain back down over him.
const FIRE_ANGLE = -74 * Math.PI / 180;
const SPREAD = 104 * Math.PI / 180;

const T_POP = 0.85;      // matches the rig's pop timing
const GRAVITY = 520;     // px/s^2

function build(count = 26, seed = 20260724) {
  const rnd = rng(seed);
  const out = [];
  for (let i = 0; i < count; i++) {
    const kind = KINDS[Math.floor(rnd() * KINDS.length)];
    const ang = FIRE_ANGLE + (rnd() - 0.5) * SPREAD;
    const speed = 430 + rnd() * 540;
    const life = 2.85 + rnd() * 0.75;
    // sized against the 1254px artboard, matching the scale of the confetti
    // that was painted into the original illustration
    const size = kind === 'circle' ? 19 + rnd() * 13 : 26 + rnd() * 26;
    out.push({
      i, kind,
      color: COLORS[Math.floor(rnd() * COLORS.length)],
      w: kind === 'circle' ? size : size * (kind === 'ribbon' ? 0.42 : 0.62),
      h: kind === 'circle' ? size : size * (kind === 'ribbon' ? 2.1 : 1.5),
      corner: kind === "ribbon" ? 7.0 : 0,
      // launch
      t0: T_POP + rnd() * 0.07,
      vx: Math.cos(ang) * speed,
      vy: Math.sin(ang) * speed,
      life,
      drag: 0.34 + rnd() * 0.42,
      // secondary motion
      rot0: rnd() * Math.PI * 2,
      spin: (rnd() - 0.5) * 7.5,             // rad/s
      swayA: 14 + rnd() * 38,                  // px
      swayW: 1.4 + rnd() * 2.6,               // rad/s
      swayP: rnd() * Math.PI * 2,
      flutW: 3.0 + rnd() * 5.0,               // scaleX oscillation
      flutP: rnd() * Math.PI * 2,
      fade: 0.55 + rnd() * 0.75,              // seconds of fade at the end
      behind: rnd() < 0.38,                   // drawn behind the character
    });
  }
  return out;
}

// State at time t. Outside its life the particle sits at the muzzle, invisible,
// which is what makes frame 0 and frame 300 identical.
function stateAt(p, t) {
  const tau = t - p.t0;
  if (tau < 0 || tau > p.life) {
    return { x: MUZZLE[0], y: MUZZLE[1], rotation: p.rot0, scaleX: 1, opacity: 0 };
  }
  // velocity bleeds off, so pieces decelerate then drift down rather than
  // flying on a clean parabola - uniform gravity reads as fake
  const k = p.drag;
  const damp = (1 - Math.exp(-k * tau)) / k;
  const x = MUZZLE[0] + p.vx * damp + p.swayA * Math.sin(p.swayW * tau + p.swayP) * smooth(tau / 0.6);
  const y = MUZZLE[1] + p.vy * damp + 0.5 * GRAVITY * tau * tau * 0.55;

  const rotation = p.rot0 + p.spin * tau;
  // scaleX swinging through zero fakes the piece turning edge-on
  const scaleX = Math.cos(p.flutW * tau + p.flutP);

  const fadeStart = p.life - p.fade;
  const opacity = tau <= fadeStart ? Math.min(1, tau / 0.06)
    : 1 - smooth((tau - fadeStart) / p.fade);

  return { x, y, rotation, scaleX, opacity: clamp01(opacity) };
}

module.exports = { build, stateAt, COLORS, MUZZLE, T_POP };
