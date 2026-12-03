// Shared helpers for Dr Vix rig modules: easing, influence-region geometry, and
// the piecewise curve used to schedule pose-level choreography.
const TAU = Math.PI * 2;
const DEG = Math.PI / 180;

const clamp01 = (v) => (v < 0 ? 0 : v > 1 ? 1 : v);
const smooth = (v) => { const t = clamp01(v); return t * t * (3 - 2 * t); };
// 0 at `from`, 1 at `to`, smooth between (works in either direction)
const ramp = (v, from, to) => smooth((v - from) / (to - from));

function distToShape(p, s) {
  if (s.t === 'disc') return Math.hypot(p[0] - s.c[0], p[1] - s.c[1]);
  // Ellipse: 0 inside, then approximate outward distance. Lets a region hug a
  // non-circular feature (the eye) and die out before reaching a neighbour
  // that must stay rigid (the monocle ring).
  if (s.t === 'ellipse') {
    const nx = (p[0] - s.c[0]) / s.a, ny = (p[1] - s.c[1]) / s.b;
    const norm = Math.hypot(nx, ny);
    return norm <= 1 ? 0 : (norm - 1) * Math.min(s.a, s.b);
  }
  // Capsule: distance to the segment a-b
  const [ax, ay] = s.a, [bx, by] = s.b;
  const dx = bx - ax, dy = by - ay;
  const len2 = dx * dx + dy * dy;
  const t = len2 === 0 ? 0 : clamp01(((p[0] - ax) * dx + (p[1] - ay) * dy) / len2);
  return Math.hypot(p[0] - (ax + t * dx), p[1] - (ay + t * dy));
}

// Raw influence of a bone at point p: radial falloff (with an optional rigid
// `core` plateau and `pow` tail sharpening, scaled by `gain`) times soft masks.
function influence(bone, p) {
  const d = distToShape(p, bone.shape);
  const core = bone.shape.core || 0;
  let w = d <= core ? 1 : smooth((bone.shape.r - d) / (bone.shape.r - core));
  if (bone.pow) w = Math.pow(w, bone.pow);
  if (w <= 0) return bone.base || 0;
  if (bone.masks) {
    for (const m of bone.masks) w *= ramp(m.axis === 'y' ? p[1] : p[0], m.from, m.to);
  }
  return Math.max(w * (bone.gain || 1), bone.base || 0);
}

// Smooth piecewise curve through (time, value) control points. Used to schedule
// writing phases; smoothstep between points keeps velocity continuous, so a
// "pause" is a genuine hold rather than a stall in a sine.
function piecewise(points) {
  return (t) => {
    if (t <= points[0][0]) return points[0][1];
    const last = points[points.length - 1];
    if (t >= last[0]) return last[1];
    for (let i = 0; i + 1 < points.length; i++) {
      const [t0, v0] = points[i], [t1, v1] = points[i + 1];
      if (t >= t0 && t <= t1) {
        return t1 === t0 ? v1 : v0 + (v1 - v0) * smooth((t - t0) / (t1 - t0));
      }
    }
    return last[1];
  };
}

module.exports = { TAU, DEG, clamp01, smooth, ramp, distToShape, influence, piecewise };
