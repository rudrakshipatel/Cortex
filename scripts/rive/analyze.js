// Measures what a rig actually does, in pixels/degrees, at every frame.
// Works without the artwork - it only evaluates the motion model.
//   RIG=./rig_write node analyze.js
const RIG = require(process.env.RIG || './rig');
const { BONES, DUR, FRAMES, worldDeltas, influence } = RIG;
const { apply } = require('./mat2d');

const f2 = (v) => v.toFixed(2);
const rng = (a) => [Math.min(...a), Math.max(...a)];

// Probe every bone at its own pivot, plus the tip of its influence region -
// that pair shows both how far a part travels and how much it rotates.
const probes = [];
for (const b of BONES) {
  probes.push({ name: b.name, p: b.pivot, xs: [], ys: [] });
  const s = b.shape;
  const tip = s.t === 'capsule' ? s.b : s.c;
  if (s.t === 'capsule' && (tip[0] !== b.pivot[0] || tip[1] !== b.pivot[1])) {
    probes.push({ name: b.name + ':tip', p: tip, xs: [], ys: [] });
  }
}
const boneRot = BONES.map(() => []);
const boneScale = BONES.map(() => []);

for (let f = 0; f <= FRAMES; f++) {
  const t = (f % FRAMES) * (DUR / FRAMES);
  const D = worldDeltas(t);
  for (const pr of probes) {
    if (!pr.bone) {
      let best = null, bw = -1;
      for (const b of BONES) {
        const w = influence(b, pr.p);
        if (w > bw) { bw = w; best = b; }
      }
      pr.bone = best.name;
    }
    const [x, y] = apply(D.get(pr.bone), pr.p[0], pr.p[1]);
    pr.xs.push(x - pr.p[0]); pr.ys.push(y - pr.p[1]);
  }
  BONES.forEach((b, i) => {
    const M = D.get(b.name);
    boneRot[i].push(Math.atan2(M[1], M[0]) * 180 / Math.PI);
    boneScale[i].push(Math.hypot(M[2], M[3]));
  });
}

console.log(`rig: ${process.env.RIG || './rig'}   anim: ${RIG.ANIM}   ` +
  `${DUR}s @ ${RIG.FPS}fps (${FRAMES} frames)\n`);

console.log('probe displacement (px):');
for (const pr of probes) {
  const [xlo, xhi] = rng(pr.xs), [ylo, yhi] = rng(pr.ys);
  const travel = Math.max(...pr.xs.map((x, i) => Math.hypot(x - pr.xs[0], pr.ys[i] - pr.ys[0])));
  if (travel < 0.02) { console.log(`  ${pr.name.padEnd(15)} [${pr.bone.padEnd(10)}] static`); continue; }
  console.log(`  ${pr.name.padEnd(15)} [${pr.bone.padEnd(10)}] ` +
    `dx ${f2(xlo)}..${f2(xhi)}  dy ${f2(ylo)}..${f2(yhi)}  travel ${f2(travel)}`);
}

console.log('\nbone world rotation (deg) / vertical scale:');
BONES.forEach((b, i) => {
  const [lo, hi] = rng(boneRot[i]);
  const [slo, shi] = rng(boneScale[i]);
  const rotting = Math.abs(hi - lo) >= 0.005;
  const scaling = Math.abs(shi - slo) >= 0.002;
  if (!rotting && !scaling) return;
  let line = `  ${b.name.padEnd(10)}`;
  line += rotting ? ` rot ${f2(lo)}..${f2(hi)} (span ${f2(hi - lo)})` : ' rot  -';
  if (scaling) line += `   scaleY ${slo.toFixed(3)}..${shi.toFixed(3)}`;
  console.log(line);
});

// Loop seam: frame 0 and frame FRAMES must be the identical pose.
let worst = 0, worstName = '';
for (const pr of probes) {
  const d = Math.hypot(pr.xs[0] - pr.xs[FRAMES], pr.ys[0] - pr.ys[FRAMES]);
  if (d > worst) { worst = d; worstName = pr.name; }
}
console.log(`\nloop seam (frame 0 vs ${FRAMES}): max probe mismatch ` +
  `${worst.toExponential(2)} px${worstName ? ' (' + worstName + ')' : ''}`);

if (RIG.blinkAmount) {
  const b = [];
  for (let f = 0; f <= FRAMES; f++) b.push(RIG.blinkAmount((f % FRAMES) * (DUR / FRAMES)));
  console.log(`blink: peak ${Math.max(...b).toFixed(2)}, ` +
    `${b.filter((v) => v > 0.5).length} frames >50% closed, ` +
    `${b.filter((v) => v > 0.01).length} frames of movement`);
}

// Writing-specific: show the stroke/pause rhythm as a timeline.
if (RIG.stroke && RIG.STROKES) {
  console.log('\nwriting rhythm:');
  const events = [];
  for (const [t0, t1, n, amp] of RIG.STROKES) {
    events.push([t0, `write ${t0.toFixed(2)}-${t1.toFixed(2)}s   ${n} strokes, amp x${amp}`]);
  }
  const S = RIG.STROKES;
  for (let i = 0; i + 1 < S.length; i++) {
    const a = S[i][1], b = S[i + 1][0];
    events.push([a, `hold  ${a.toFixed(2)}-${b.toFixed(2)}s   (${(b - a).toFixed(2)}s)`]);
  }
  events.sort((x, y) => x[0] - y[0]);
  for (const [, line] of events) console.log('  ' + line);

  const lp = [], lift = [];
  for (let f = 0; f <= FRAMES; f++) {
    const t = (f % FRAMES) * (DUR / FRAMES);
    lp.push(RIG.linePos(t)); lift.push(RIG.penLift(t));
  }
  console.log(`  line advance ${f2(Math.min(...lp))}..${f2(Math.max(...lp))} px, ` +
    `max pen lift ${f2(Math.max(...lift))} px`);
}
