// Builds a Dr Vix .riv: a single untouched sprite, skinned with a non-uniform
// structured mesh and driven by a flat, analytically-composed skeleton.
//
// The pose lives entirely in a rig module (RIG env var, default ./rig), which
// supplies the skeleton, the motion model, the mesh grid and the animation name.
const fs = require('fs');
const path = require('path');
const { RivFile, varuintArray } = require('./rivwrite');
const RIG = require(process.env.RIG || './rig');
const { BONES, BONE_INDEX, DUR, FPS, FRAMES, influence, worldDeltas, GRID } = RIG;
const ANIM = RIG.ANIM || 'Idle_Wave';
const { boneParams } = require('./mat2d');

const DIR = __dirname;
const meta = JSON.parse(fs.readFileSync(path.join(DIR, process.env.META || 'meta.json'), 'utf8'));
const png = fs.readFileSync(path.join(DIR, process.env.ASSET || 'vix_crop.png'));
const alpha = fs.readFileSync(path.join(DIR, 'alpha.raw'));   // srcW*srcH bytes
const SW = meta.srcW, SH = meta.srcH;
const [CX0, CY0] = meta.crop;

// --- layered mode: some bones drive RIGID image cutouts (real limbs) instead of
// skinning the body mesh. The body texture has those limbs removed + inpainted,
// so each limb rotates as a solid piece with nothing warping behind it.
const LAYERS_FILE = process.env.LAYERS_FILE || RIG.LAYERS_FILE;
const layersMeta = LAYERS_FILE
  ? JSON.parse(fs.readFileSync(path.join(DIR, LAYERS_FILE), 'utf8')) : null;
const layerByName = new Map((layersMeta ? layersMeta.layers : []).map((l) => [l.name, l]));
const isLayer = (name) => layerByName.has(name);
// bones that skin the body mesh (everything that isn't a rigid cutout)
const skinBones = BONES.filter((b) => !isLayer(b.name));
const alphaAt = (x, y) =>
  (x < 0 || y < 0 || x >= SW || y >= SH) ? 0 : alpha[y * SW + x];

// ------------------------------------------------------------------ mesh grid
// Structured but non-uniform: dense where deformation detail matters (eye for
// the blink, ears, the waving arm), coarse over flat areas like the coat.
function breakpoints(lo, hi, coarse, fineRanges) {
  const s = new Set();
  for (let v = lo; v < hi; v += coarse) s.add(Math.round(v));
  s.add(hi);
  for (const [a, b, step] of fineRanges) {
    for (let v = Math.max(lo, a); v <= Math.min(hi, b); v += step) s.add(Math.round(v));
  }
  return [...s].sort((p, q) => p - q);
}

// Grid extent and refinement come from the rig, since where detail is needed
// depends entirely on the pose.
const xs = breakpoints(GRID.x0, GRID.x1, GRID.coarse, GRID.fineX);
const ys = breakpoints(GRID.y0, GRID.y1, GRID.coarse, GRID.fineY);

// Keep only quads that actually cover artwork (plus a margin so the silhouette
// and its soft edge are always fully enclosed).
const MARGIN = 6;
function quadHasContent(x0, y0, x1, y1) {
  const step = 4;
  for (let y = y0 - MARGIN; y <= y1 + MARGIN; y += step) {
    for (let x = x0 - MARGIN; x <= x1 + MARGIN; x += step) {
      if (alphaAt(x | 0, y | 0) > 2) return true;
    }
  }
  return false;
}

const gridId = (ix, iy) => iy * xs.length + ix;
const usedGrid = new Set();
const quads = [];
for (let iy = 0; iy + 1 < ys.length; iy++) {
  for (let ix = 0; ix + 1 < xs.length; ix++) {
    if (!quadHasContent(xs[ix], ys[iy], xs[ix + 1], ys[iy + 1])) continue;
    quads.push([ix, iy]);
    for (const [a, b] of [[ix, iy], [ix + 1, iy], [ix, iy + 1], [ix + 1, iy + 1]]) {
      usedGrid.add(gridId(a, b));
    }
  }
}

// Compact vertex list + index remap
const remap = new Map();
const verts = [];
for (const gid of [...usedGrid].sort((a, b) => a - b)) {
  const ix = gid % xs.length, iy = (gid - (gid % xs.length)) / xs.length;
  remap.set(gid, verts.length);
  verts.push([xs[ix], ys[iy]]);
}
const tris = [];
for (const [ix, iy] of quads) {
  const a = remap.get(gridId(ix, iy)), b = remap.get(gridId(ix + 1, iy));
  const c = remap.get(gridId(ix + 1, iy + 1)), d = remap.get(gridId(ix, iy + 1));
  tris.push(a, b, c, a, c, d);
}
if (verts.length > 65535) throw new Error('too many vertices for uint16 indices');

// ------------------------------------------------------------------- weights
// Raw influences -> keep the 4 strongest -> normalise -> quantise to /255.
const MAX_INF = 4;
const weights = verts.map((p) => {
  // only skin bones deform the body mesh; `i` is the tendon slot (skinBones order)
  let inf = skinBones.map((b, i) => ({ i, w: influence(b, p) })).filter((e) => e.w > 1e-4);
  inf.sort((a, b) => b.w - a.w);
  inf = inf.slice(0, MAX_INF);
  let total = inf.reduce((s, e) => s + e.w, 0);
  if (total <= 0) inf = [{ i: 0, w: 1 }], total = 1;      // fall back to root
  // quantise so the bytes sum to exactly 255
  const q = inf.map((e) => ({ i: e.i, v: Math.round((e.w / total) * 255) }));
  let drift = 255 - q.reduce((s, e) => s + e.v, 0);
  q[0].v += drift;
  return q.filter((e) => e.v > 0);
});

// ------------------------------------------------------- bake the animation
const PROPS = [
  { name: 'x', key: 90, tol: 0.03, def: null },   // def filled from rest pose
  { name: 'y', key: 91, tol: 0.03, def: null },
  { name: 'rotation', key: 15, tol: 0.03 * Math.PI / 180, def: 0 },
  { name: 'scaleX', key: 16, tol: 0.0004, def: 1 },
  { name: 'scaleY', key: 17, tol: 0.0004, def: 1 },
];

// frame 0..FRAMES inclusive; frame FRAMES repeats frame 0 so the loop is seamless
const samples = BONES.map(() => ({ x: [], y: [], rotation: [], scaleX: [], scaleY: [] }));
for (let f = 0; f <= FRAMES; f++) {
  const t = (f % FRAMES) * (DUR / FRAMES);
  const deltas = worldDeltas(t);
  BONES.forEach((b, bi) => {
    const p = boneParams(deltas.get(b.name), b.pivot);
    samples[bi].x.push(p.x);
    samples[bi].y.push(p.y);
    samples[bi].rotation.push(p.rotation);
    samples[bi].scaleX.push(p.scaleX);
    samples[bi].scaleY.push(p.scaleY);
  });
}

// --- cubic bezier easing, matching Rive's CubicInterpolator
function bezierEase(x1, y1, x2, y2) {
  const cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx;
  const cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by;
  const fx = (t) => ((ax * t + bx) * t + cx) * t;
  const fy = (t) => ((ay * t + by) * t + cy) * t;
  const dx = (t) => (3 * ax * t + 2 * bx) * t + cx;
  return (u) => {
    if (u <= 0) return 0;
    if (u >= 1) return 1;
    let t = u;
    for (let i = 0; i < 10; i++) {
      const e = fx(t) - u;
      if (Math.abs(e) < 1e-7) break;
      const d = dx(t);
      if (Math.abs(d) < 1e-9) break;
      t -= e / d;
      if (t < 0) t = 0; else if (t > 1) t = 1;
    }
    return fy(t);
  };
}
const EASERS = [
  { name: 'linear', p: [1 / 3, 1 / 3, 2 / 3, 2 / 3] },
  { name: 'easeInOut', p: [0.42, 0, 0.58, 1] },
];
EASERS.forEach((e) => (e.f = bezierEase(...e.p)));

// Greedy keyframe reduction: insert keys at the worst-reconstructed frame until
// every frame is within tolerance. Each segment picks the easer that fits best.
function reduce(values, tol) {
  const N = values.length;
  let keys = [0, N - 1];
  const segEaser = new Map();

  const fitSegment = (k0, k1) => {
    const v0 = values[k0], v1 = values[k1];
    let best = null;
    for (const e of EASERS) {
      let maxErr = 0, at = k0;
      for (let f = k0 + 1; f < k1; f++) {
        const u = (f - k0) / (k1 - k0);
        const err = Math.abs(v0 + (v1 - v0) * e.f(u) - values[f]);
        if (err > maxErr) { maxErr = err; at = f; }
      }
      if (!best || maxErr < best.maxErr) best = { e, maxErr, at };
    }
    return best;
  };

  for (let guard = 0; guard < N; guard++) {
    let worst = null;
    for (let i = 0; i + 1 < keys.length; i++) {
      const fit = fitSegment(keys[i], keys[i + 1]);
      segEaser.set(keys[i], fit.e);
      if (!worst || fit.maxErr > worst.maxErr) worst = { ...fit, i };
    }
    if (!worst || worst.maxErr <= tol) break;
    keys.push(worst.at);
    keys.sort((a, b) => a - b);
  }
  // final easer pass
  for (let i = 0; i + 1 < keys.length; i++) {
    segEaser.set(keys[i], fitSegment(keys[i], keys[i + 1]).e);
  }
  return keys.map((f) => ({ frame: f, value: values[f], easer: segEaser.get(f) || EASERS[0] }));
}

// ------------------------------------------------------------------- emit
const f = new RivFile();
f.add('Backboard', {});
// Declared size is the encoded texture's pixel size; the mesh's normalised UVs
// keep the rig identical no matter what resolution the texture ships at.
// Body texture is asset 0; each rigid limb cutout gets its own asset after it.
f.add('ImageAsset', {
  name: 'DrVix_art',
  width: meta.texW || meta.cropW,
  height: meta.texH || meta.cropH,
});
f.add('FileAssetContents', { bytes: png });

const layerAssetId = new Map();   // layer name -> assetId
if (layersMeta) {
  let aid = 1;
  for (const l of layersMeta.layers) {
    f.add('ImageAsset', { name: l.name, width: l.w, height: l.h });
    f.add('FileAssetContents', { bytes: fs.readFileSync(path.join(DIR, l.file)) });
    layerAssetId.set(l.name, aid++);
  }
}

f.add('Artboard', {
  name: 'DrVix', width: SW, height: SH,
  originX: 0, originY: 0, x: 0, y: 0,
});

// Skin bones are flat RootBones under the artboard (anatomically placed pivots).
// Layer bones become Nodes (emitted later, each parenting a rigid limb Image).
const boneObj = new Map();   // name -> emitted object
skinBones.forEach((b) => {
  boneObj.set(b.name, f.add('RootBone', {
    name: b.name, parentId: 0,
    x: b.pivot[0], y: b.pivot[1], rotation: 0, scaleX: 1, scaleY: 1, length: 40,
  }));
});

// --- vector confetti (optional; supplied by the rig module) --------------
// Real Rive shapes, so each piece animates independently. Drawables paint in
// the order they appear, so pieces flagged `behind` are emitted before the
// sprite and the rest after it, giving the burst some depth.
const PARTICLES = RIG.PARTICLES || [];
const particleObjs = new Map();
function emitParticle(p) {
  const argb = ((0xff << 24) | parseInt(p.color.slice(1), 16)) >>> 0;
  const s = f.add('Shape', {
    name: `${p.tag || 'confetti'}_${String(p.i).padStart(2, '0')}_${p.kind}`, parentId: 0,
    x: 0, y: 0, rotation: 0, scaleX: 1, scaleY: 1, opacity: 0,
  });
  if (p.kind === 'circle') {
    f.add('Ellipse', { name: 'path', parentId: s.abIndex,
      width: p.w, height: p.h, originX: 0.5, originY: 0.5 });
  } else if (p.kind === 'star') {
    f.add('Star', { name: 'path', parentId: s.abIndex,
      width: p.w, height: p.h, originX: 0.5, originY: 0.5,
      points: p.points || 5, innerRadius: p.innerRadius != null ? p.innerRadius : 0.45,
      cornerRadius: p.corner || 0 });
  } else {
    f.add('Rectangle', { name: 'path', parentId: s.abIndex,
      width: p.w, height: p.h, originX: 0.5, originY: 0.5,
      linkCornerRadius: true, cornerRadiusTL: p.corner });
  }
  const fill = f.add('Fill', { name: 'fill', parentId: s.abIndex, fillRule: 0, isVisible: true });
  f.add('SolidColor', { name: 'color', parentId: fill.abIndex, colorValue: argb });
  particleObjs.set(p.i, s);
}
for (const p of PARTICLES) if (p.behind) emitParticle(p);

// The sprite. Its own transform is irrelevant once skinned (Mesh::draw skips the
// parent transform when a skin is present) but is kept sane for the editor.
const img = f.add('Image', {
  name: 'DrVix_sprite', parentId: 0, assetId: 0,
  x: CX0 + meta.cropW / 2, y: CY0 + meta.cropH / 2,
  originX: 0.5, originY: 0.5,
});

const mesh = f.add('Mesh', {
  name: 'DrVix_mesh', parentId: img.abIndex,
  triangleIndexBytes: varuintArray(tris),
});

// Vertices must be emitted in index order - Mesh::m_Vertices order is the
// vertex buffer order the triangle indices refer to. Every vertex needs a
// Weight: Skin::deform dereferences it unconditionally.
verts.forEach((p, i) => {
  const v = f.add('MeshVertex', {
    parentId: mesh.abIndex,
    x: p[0], y: p[1],
    u: (p[0] - CX0) / meta.cropW,
    v: (p[1] - CY0) / meta.cropH,
  }, { label: `v${i}` });
  const q = weights[i];
  let values = 0, indices = 0;
  q.forEach((e, k) => {
    values += e.v * Math.pow(256, k);
    indices += (e.i + 1) * Math.pow(256, k);   // tendon slot is 1-based
  });
  f.add('Weight', { parentId: v.abIndex, values, indices });
});

// Confetti that sits in front of the character
for (const p of PARTICLES) if (!p.behind) emitParticle(p);

// Skin binds the mesh's rest coordinates into world space: identity, because the
// vertices are already authored in artboard space.
const skin = f.add('Skin', {
  parentId: mesh.abIndex, xx: 1, xy: 0, yx: 0, yy: 1, tx: 0, ty: 0,
});
// One tendon per skin bone, in skinBones order (that order is the weight slot).
// Bind = the bone's rest world transform, so at rest every delta is identity.
skinBones.forEach((b) => f.add('Tendon', {
  parentId: skin.abIndex, boneId: boneObj.get(b.name).abIndex,
  xx: 1, xy: 0, yx: 0, yy: 1, tx: b.pivot[0], ty: b.pivot[1],
}, { label: `tendon:${b.name}` }));

// --- rigid limb layers: a Node at the joint pivot parents the cutout Image, so
// the limb rotates as one solid piece (no mesh, no warp). Emitted after the body
// mesh so they paint on top, in list order (upper arm -> forearm -> paw).
const layerNode = new Map();   // name -> Node object
if (layersMeta) {
  for (const l of layersMeta.layers) {
    const b = BONES[BONE_INDEX.get(l.name)];
    const [px, py] = b.pivot;
    const [x0, y0, x1, y1] = l.crop;
    const node = f.add('Node', {
      name: `${l.name}_pivot`, parentId: 0,
      x: px, y: py, rotation: 0, scaleX: 1, scaleY: 1,
    });
    f.add('Image', {
      name: l.name, parentId: node.abIndex, assetId: layerAssetId.get(l.name),
      x: (x0 + x1) / 2 - px, y: (y0 + y1) / 2 - py, originX: 0.5, originY: 0.5,
    });
    boneObj.set(l.name, node);
    layerNode.set(l.name, node);
  }
}

// Interpolators live in the artboard object table and are referenced by index.
const interp = {};
for (const e of EASERS) {
  interp[e.name] = f.add('CubicEaseInterpolator',
    { x1: e.p[0], y1: e.p[1], x2: e.p[2], y2: e.p[3] }, { label: e.name });
}

f.add('LinearAnimation', {
  name: ANIM, fps: FPS, duration: FRAMES, speed: 1, loopValue: 1,
});

// Node uses x=13/y=14; RootBone uses x=90/y=91. rotation/scale share keys.
const NODE_KEY = { x: 13, y: 14 };
let keyCount = 0, propCount = 0;
BONES.forEach((b, bi) => {
  const varying = PROPS.filter((pr) => {
    const v = samples[bi][pr.name];
    return Math.max(...v) - Math.min(...v) > pr.tol;
  });
  if (varying.length === 0) return;

  const asNode = isLayer(b.name);
  f.add('KeyedObject', { objectId: boneObj.get(b.name).abIndex });
  for (const pr of varying) {
    const key = asNode && NODE_KEY[pr.name] != null ? NODE_KEY[pr.name] : pr.key;
    f.add('KeyedProperty', { propertyKey: key });
    const keys = reduce(samples[bi][pr.name], pr.tol);
    for (const k of keys) {
      f.add('KeyFrameDouble', {
        frame: k.frame,
        interpolationType: 2,                       // cubic (0 would mean hold)
        interpolatorId: interp[k.easer.name].abIndex,
        value: k.value,
      });
      keyCount++;
    }
    propCount++;
  }
});

// --- confetti keyframes. Shapes are Nodes, so x/y are keys 13/14 (bones use
// 90/91). Tolerances are looser than the character's: these are small, fast,
// short-lived pieces where sub-pixel accuracy buys nothing but keyframes.
const SHAPE_PROPS = [
  { name: 'x', key: 13, tol: 0.25 },
  { name: 'y', key: 14, tol: 0.25 },
  { name: 'rotation', key: 15, tol: 0.5 * Math.PI / 180 },
  { name: 'scaleX', key: 16, tol: 0.006 },
  { name: 'scaleY', key: 17, tol: 0.006 },
  { name: 'opacity', key: 18, tol: 0.005 },
];
let particleKeys = 0;
for (const p of PARTICLES) {
  const obj = particleObjs.get(p.i);
  const cols = { x: [], y: [], rotation: [], scaleX: [], scaleY: [], opacity: [] };
  for (let fr = 0; fr <= FRAMES; fr++) {
    const st = RIG.particleAt(p, (fr % FRAMES) * (DUR / FRAMES));
    cols.x.push(st.x); cols.y.push(st.y);
    cols.rotation.push(st.rotation); cols.scaleX.push(st.scaleX);
    cols.scaleY.push(st.scaleY != null ? st.scaleY : st.scaleX);
    cols.opacity.push(st.opacity);
  }
  const varying = SHAPE_PROPS.filter((pr) =>
    Math.max(...cols[pr.name]) - Math.min(...cols[pr.name]) > pr.tol);
  if (!varying.length) continue;
  f.add('KeyedObject', { objectId: obj.abIndex });
  for (const pr of varying) {
    f.add('KeyedProperty', { propertyKey: pr.key });
    for (const k of reduce(cols[pr.name], pr.tol)) {
      f.add('KeyFrameDouble', {
        frame: k.frame, interpolationType: 2,
        interpolatorId: interp[k.easer.name].abIndex, value: k.value,
      });
      particleKeys++;
    }
  }
}

const buf = f.serialize();
const out = path.join(DIR, process.env.OUT || 'DrVix_Idle_Wave.riv');
fs.writeFileSync(out, buf);

console.log(`grid            ${xs.length} x ${ys.length} breakpoints (non-uniform)`);
console.log(`quads kept      ${quads.length} of ${(xs.length - 1) * (ys.length - 1)}`);
console.log(`vertices        ${verts.length}`);
console.log(`triangles       ${tris.length / 3}`);
console.log(`bones           ${BONES.length}`);
console.log(`animated props  ${propCount}`);
console.log(`keyframes       ${keyCount} character + ${particleKeys} confetti`);
if (PARTICLES.length) console.log(`confetti        ${PARTICLES.length} pieces (${PARTICLES.filter(p=>p.behind).length} behind)`);
console.log(`artboard objs   ${f.objects.filter(o => o.abIndex !== null).length}`);
console.log(`asset png       ${(png.length / 1024).toFixed(1)} KB`);
console.log(`rig overhead    ${((buf.length - png.length) / 1024).toFixed(1)} KB`);
console.log(`-> ${out}  ${(buf.length / 1024).toFixed(1)} KB`);
