// Vector star sparkles for Success_Clap.
//
// Small Rive `Star` shapes that pop (scale up) and fade near the paws on each
// clap contact, then vanish. Each sparkle is a pure function of time and is
// fully transparent everywhere except a short burst around its clap, so the
// loop seam is exact.
const { smooth, clamp01 } = require('./rigkit');

function rng(seed) {
  let s = seed >>> 0;
  return () => { s = (s * 1664525 + 1013904223) >>> 0; return s / 4294967296; };
}

// Warm golds, matching the painted stars in the artwork.
const COLORS = ['#F6B93B', '#F7C948', '#FADA5E', '#F0A500', '#FFD976'];

// Build sparkles clustered near a point, assigned to a set of times.
// `origin` is the centre; `times` are the moments they pop.
// `opts` tunes the look: { fan, spread, dist, size, rise, peak, up, life,
//   colors, twinkle }. `twinkle:true` gives a slow symmetric fade in/out for a
// gentle idle sparkle instead of a snappy impact pop.
function build(origin, times, perTime = 3, seed = 77, opts = {}) {
  const rnd = rng(seed);
  const cols = opts.colors || COLORS;
  const fan = opts.fan != null ? opts.fan : -0.15;
  const spread = opts.spread != null ? opts.spread : 1.3;
  const distR = opts.dist || [26, 118];
  const sizeR = opts.size || [20, 46];
  const riseR = opts.rise || [24, 64];
  const peakR = opts.peak || [0.8, 1.3];
  const upR = opts.up || [0.09, 0.14];
  const lifeR = opts.life || [0.42, 0.64];
  const jitter = opts.jitter != null ? opts.jitter : 0.06;
  const out = [];
  let i = 0;
  for (const tc of times) {
    const n = perTime + (opts.plusHalf === false ? 0 : (rnd() < 0.5 ? 1 : 0));
    for (let k = 0; k < n; k++) {
      const ang = (fan + rnd() * spread) * Math.PI;
      const dist = distR[0] + rnd() * (distR[1] - distR[0]);
      out.push({
        i: i++, kind: 'star', tag: 'sparkle',
        color: cols[Math.floor(rnd() * cols.length)],
        points: rnd() < 0.5 ? 4 : 5,
        innerRadius: 0.36 + rnd() * 0.16,
        size: sizeR[0] + rnd() * (sizeR[1] - sizeR[0]),
        cx: origin[0] + Math.cos(ang) * dist * 0.7,
        cy: origin[1] + Math.sin(ang) * dist,
        tc: tc + (rnd() - 0.5) * jitter,
        rise: riseR[0] + rnd() * (riseR[1] - riseR[0]),
        driftA: ang,
        rot0: rnd() * Math.PI * 2,
        spin: (rnd() - 0.5) * 3.0,
        peak: peakR[0] + rnd() * (peakR[1] - peakR[0]),
        up: upR[0] + rnd() * (upR[1] - upR[0]),
        life: lifeR[0] + rnd() * (lifeR[1] - lifeR[0]),
        twinkle: !!opts.twinkle,
      });
    }
  }
  // A sparkle must finish (scale + opacity back to 0) before the loop closes,
  // or it pops at the seam. Clamp life so tc + life stays under the duration.
  const DUR = 5.0, MARGIN = 0.06;
  for (const s of out) {
    s.life = Math.min(s.life, DUR - MARGIN - s.tc);
    s.up = Math.min(s.up, s.life * 0.5);
    s.w = s.size; s.h = s.size; s.corner = 0;
  }
  return out;
}

function stateAt(p, t) {
  const d = t - p.tc;
  if (d < -0.02 || d > p.life) {
    return { x: p.cx, y: p.cy, rotation: p.rot0, scaleX: 0, scaleY: 0, opacity: 0 };
  }
  let sc, op;
  if (p.twinkle) {
    // gentle symmetric fade in/out: scale and opacity rise then fall together
    const e = d < p.up ? smooth(d / p.up)
      : 1 - smooth((d - p.up) / (p.life - p.up));
    sc = p.peak * e;
    op = e;
  } else {
    // snappy impact: fast pop to peak, then ease back down
    if (d < p.up) sc = p.peak * smooth(d / p.up);
    else sc = p.peak * (1 - 0.85 * smooth((d - p.up) / (p.life - p.up)));
    const fadeStart = p.life * 0.45;
    op = d < 0.05 ? smooth(d / 0.05)
      : d > fadeStart ? 1 - smooth((d - fadeStart) / (p.life - fadeStart)) : 1;
  }
  const prog = clamp01(d / p.life);
  const drift = p.rise * smooth(prog);
  return {
    x: p.cx + Math.cos(p.driftA) * drift * 0.7,
    y: p.cy + Math.sin(p.driftA) * drift,
    rotation: p.rot0 + p.spin * Math.max(0, d),
    scaleX: Math.max(0, sc), scaleY: Math.max(0, sc),
    opacity: clamp01(op),
  };
}

module.exports = { build, stateAt, COLORS };
