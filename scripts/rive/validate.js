// Loads a .riv with the real Rive WASM runtime and reports what it found.
const fs = require('fs');
const path = require('path');

// Emscripten's canvas build touches a few DOM globals during init. We only ever
// parse + advance (never rasterize), so a stub is enough.
if (typeof globalThis.document === 'undefined') {
  const fakeCanvas = { width: 0, height: 0, getContext: () => null, addEventListener() {}, style: {} };
  globalThis.document = {
    createElement: () => fakeCanvas,
    querySelector: () => null,
    addEventListener() {},
    documentElement: { style: {} },
  };
  globalThis.window = globalThis;
  globalThis.navigator = globalThis.navigator || { userAgent: 'node' };
}
// PNG decode goes through HTMLImageElement in the canvas runtime. We don't
// rasterize here, so report success with the known intrinsic size.
if (typeof globalThis.Image === 'undefined') {
  globalThis.Image = class {
    constructor() { this.width = 1024; this.height = 1024; this.onload = null; this.onerror = null; }
    set src(_v) { setTimeout(() => this.onload && this.onload(), 0); }
    get src() { return ''; }
  };
}
if (!globalThis.URL.createObjectURL) {
  globalThis.URL.createObjectURL = () => 'blob:stub';
  globalThis.URL.revokeObjectURL = () => {};
}

async function main() {
  const target = process.argv[2];
  const bytes = fs.readFileSync(target);
  const RiveCanvas = require('@rive-app/canvas-advanced').default;
  const rive = await RiveCanvas({
    wasmBinary: fs.readFileSync(
      path.join(__dirname, 'node_modules/@rive-app/canvas-advanced/rive.wasm')),
  });

  const file = await rive.load(new Uint8Array(bytes));
  if (!file) { console.log('LOAD FAILED (null file)'); process.exit(1); }

  console.log(`LOADED  ${target}  ${bytes.length} bytes`);
  const n = file.artboardCount();
  console.log(`artboards: ${n}`);
  for (let i = 0; i < n; i++) {
    const ab = file.artboardByIndex(i);
    console.log(`  [${i}] "${ab.name}"  ${ab.bounds.maxX - ab.bounds.minX} x ${ab.bounds.maxY - ab.bounds.minY}`);
    console.log(`      animations: ${ab.animationCount()}`);
    for (let a = 0; a < ab.animationCount(); a++) {
      const an = ab.animationByIndex(a);
      console.log(`        - "${an.name}"  fps=${an.fps} duration=${an.duration} frames ` +
        `(${(an.duration / an.fps).toFixed(3)}s) loop=${an.loopValue}`);
    }
    console.log(`      state machines: ${ab.stateMachineCount()}`);

    // artboardByIndex already hands back an instance; advance it through a full
    // cycle so bad object/interpolator/bone references surface as errors.
    if (ab.animationCount() > 0) {
      const anim = ab.animationByIndex(0);
      const ai = new rive.LinearAnimationInstance(anim, ab);
      const steps = 120;
      const dt = (anim.duration / anim.fps) / steps;
      for (let s = 0; s < steps; s++) { ai.advance(dt); ai.apply(1); ab.advance(dt); }
      console.log(`      advanced ${steps} steps through "${anim.name}" without error`);
      ai.delete();
    }
  }
  file.delete();
  console.log('OK');
}
main().catch(e => { console.error('ERROR:', e && e.message ? e.message : e); process.exit(1); });
