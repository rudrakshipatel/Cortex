// Render review stills: node tools/stills.mjs 30 90 200 ...   → work/stills/f####.png
import path from "node:path";
import { bundle } from "@remotion/bundler";
import { renderStill, selectComposition } from "@remotion/renderer";
const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), "..");
const frames = process.argv.slice(2).map(Number);
const browserExecutable = "/Users/rudrakshipatel/Downloads/videos/node_modules/.remotion/chrome-headless-shell/mac-arm64/chrome-headless-shell-mac-arm64/chrome-headless-shell";
const serveUrl = await bundle({ entryPoint: path.join(root, "src/index.ts"), publicDir: path.join(root, "public") });
const comp = await selectComposition({ serveUrl, id: "CortexIntro", browserExecutable, chromiumOptions: { gl: "angle" } });
for (const frame of frames) {
  const out = path.join(root, "work/stills", `f${String(frame).padStart(4, "0")}.png`);
  await renderStill({ serveUrl, composition: comp, frame, output: out, browserExecutable, chromiumOptions: { gl: "angle" }, scale: 0.5, timeoutInMilliseconds: 90000 });
  console.log("still", frame);
}
