// Rive Mat2D algebra. Layout [xx, xy, yx, yy, tx, ty]:
//   x' = xx*x + yx*y + tx
//   y' = xy*x + yy*y + ty
// (matches Mat2D::fromRotation -> {c, s, -s, c, 0, 0} and scaleByValues scaling
//  columns (0,1) by sx and (2,3) by sy)
const I = [1, 0, 0, 1, 0, 0];

function mul(a, b) { // a after b
  return [
    a[0] * b[0] + a[2] * b[1],
    a[1] * b[0] + a[3] * b[1],
    a[0] * b[2] + a[2] * b[3],
    a[1] * b[2] + a[3] * b[3],
    a[0] * b[4] + a[2] * b[5] + a[4],
    a[1] * b[4] + a[3] * b[5] + a[5],
  ];
}
const translate = (x, y) => [1, 0, 0, 1, x, y];
const rotate = (r) => { const c = Math.cos(r), s = Math.sin(r); return [c, s, -s, c, 0, 0]; };
const scale = (sx, sy) => [sx, 0, 0, sy, 0, 0];
const apply = (m, x, y) => [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]];

// A local delta acting about pivot p: optional rotation, scale, then translation.
function localDelta({ pivot, rot = 0, sx = 1, sy = 1, tx = 0, ty = 0 }) {
  const [px, py] = pivot;
  let m = translate(px, py);
  if (rot !== 0) m = mul(m, rotate(rot));
  if (sx !== 1 || sy !== 1) m = mul(m, scale(sx, sy));
  m = mul(m, translate(-px, -py));
  if (tx !== 0 || ty !== 0) m = mul(translate(tx, ty), m);
  return m;
}

// Decompose a world delta M into the Rive bone properties (x, y, rotation,
// scaleX, scaleY) for a bone whose REST world transform is translate(B).
// Solves  translate(x,y) . R(rot) . S . translate(-B) == M.
function boneParams(M, B) {
  const A = mul(M, translate(B[0], B[1]));
  const rot = Math.atan2(A[1], A[0]);
  const sx = Math.hypot(A[0], A[1]);
  const sy = Math.hypot(A[2], A[3]);
  return { x: A[4], y: A[5], rotation: rot, scaleX: sx, scaleY: sy };
}

module.exports = { I, mul, translate, rotate, scale, apply, localDelta, boneParams };
