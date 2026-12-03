import React, { useEffect, useRef, useState } from "react";
import { continueRender, delayRender, staticFile, useCurrentFrame, useVideoConfig } from "remotion";
// @ts-ignore — the advanced runtime ships an .mjs entry without types we need
import RiveWebGL from "@rive-app/webgl2-advanced";

/**
 * Renders one of the real Dr. Vix (doctor mascot) Rive animations (public/rive/*.riv) at an
 * exact time. Every frame is a pure function of the frame number: the
 * animation is replayed from t=0 in fixed 1/60s steps, so secondary motion
 * resolves the same way no matter which order Remotion renders frames in.
 */
type Props = { file: string; size: number; startFrame?: number; speed?: number; style?: React.CSSProperties };

let runtimePromise: Promise<any> | null = null;
const getRuntime = () => {
  if (!runtimePromise) {
    runtimePromise = RiveWebGL({ locateFile: () => staticFile("rive/rive-webgl2.wasm") });
  }
  return runtimePromise;
};
const fileCache = new Map<string, Promise<any>>();
const loadFile = (rive: any, name: string) => {
  if (!fileCache.has(name)) {
    fileCache.set(
      name,
      fetch(staticFile(`rive/${name}`))
        .then((r) => r.arrayBuffer())
        .then((b) => rive.load(new Uint8Array(b)))
        .then((f: any) => new Promise((res) => setTimeout(() => res(f), 700))),
    );
  }
  return fileCache.get(name)!;
};

export const RiveMascot: React.FC<Props> = ({ file, size, startFrame = 0, speed = 1, style }) => {
  const frame = useCurrentFrame();
  const { fps } = useVideoConfig();
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const [ctx, setCtx] = useState<{ rive: any; file: any; renderer: any } | null>(null);
  const [handle] = useState(() => delayRender(`rive ${file}`, { timeoutInMilliseconds: 60000 }));

  useEffect(() => {
    let alive = true;
    (async () => {
      const rive = await getRuntime();
      const rf = await loadFile(rive, file);
      if (!alive || !canvasRef.current) return;
      const renderer = rive.makeRenderer(canvasRef.current);
      setCtx({ rive, file: rf, renderer });
    })();
    return () => { alive = false; };
  }, [file]);

  useEffect(() => {
    if (!ctx || !canvasRef.current) return;
    const { rive, file: rf, renderer } = ctx;
    const ab = rf.artboardByIndex(0);
    const anim = ab.animationByIndex(0);
    const ai = new rive.LinearAnimationInstance(anim, ab);
    const t = Math.max(0, ((frame - startFrame) / fps) * speed);
    const step = 1 / 60;
    const n = Math.floor(t / step);
    ai.apply(1); ab.advance(0);
    for (let s = 0; s < n; s++) { ai.advance(step); ai.apply(1); ab.advance(step); }
    const rem = t - n * step;
    if (rem > 0) { ai.advance(rem); ai.apply(1); ab.advance(rem); }
    const cv = canvasRef.current;
    renderer.clear();
    renderer.save();
    renderer.align(rive.Fit.contain, rive.Alignment.center, { minX: 0, minY: 0, maxX: cv.width, maxY: cv.height }, ab.bounds);
    ab.draw(renderer);
    renderer.restore();
    renderer.flush();
    ai.delete();
    ab.delete();
    continueRender(handle);
  }, [ctx, frame, fps, startFrame, speed, handle]);

  return <canvas ref={canvasRef} width={size * 2} height={size * 2} style={{ width: size, height: size, ...style }} />;
};
