import React from "react";
import {
  AbsoluteFill,
  Easing,
  Img,
  interpolate,
  OffthreadVideo,
  Sequence,
  staticFile,
  useCurrentFrame,
  useVideoConfig,
} from "remotion";
import { loadFont as loadManrope } from "@remotion/google-fonts/Manrope";
import { loadFont as loadNunito } from "@remotion/google-fonts/Nunito";

export const { fontFamily: MANROPE } = loadManrope("normal", { weights: ["500", "600", "700", "800"], subsets: ["latin"] });
export const { fontFamily: NUNITO } = loadNunito("normal", { weights: ["800", "900"], subsets: ["latin"] });

// Brand palette. Primary/secondary are the brand colours from the brief;
// navy matches the app icon's background.
export const C = {
  navy: "#08111F",
  navy2: "#0E1A2E",
  teal: "#4192A4",
  tealLight: "#7CC7D6",
  orange: "#E6864D",
  orangeLight: "#F2A774",
  cream: "#FBF4E9",
  white: "#FFFFFF",
  muted: "rgba(226,234,245,0.62)",
};

export const ease = Easing.bezier(0.16, 1, 0.3, 1); // expo-out feel
export const easeInOut = Easing.bezier(0.65, 0, 0.35, 1);
export const clamp = { extrapolateLeft: "clamp", extrapolateRight: "clamp" } as const;

/** 0→1 progress between two frames with easing. */
export const prog = (f: number, a: number, b: number, e = ease) => interpolate(f, [a, b], [0, 1], { ...clamp, easing: e });

// ---------------------------------------------------------------------------
// Background: deep navy with two slow brand-coloured light pools + fine grain.
// ---------------------------------------------------------------------------
export const Backdrop: React.FC<{ intensity?: number; warm?: number }> = ({ intensity = 1, warm = 1 }) => {
  const f = useCurrentFrame();
  const t = f / 30;
  const ax = 30 + Math.sin(t * 0.35) * 8, ay = 22 + Math.cos(t * 0.27) * 6;
  const bx = 72 + Math.cos(t * 0.3) * 8, by = 78 + Math.sin(t * 0.22) * 6;
  return (
    <AbsoluteFill style={{ background: C.navy }}>
      <AbsoluteFill
        style={{
          background: `radial-gradient(60% 38% at ${ax}% ${ay}%, rgba(65,146,164,${0.34 * intensity}) 0%, rgba(65,146,164,0) 70%),
             radial-gradient(55% 34% at ${bx}% ${by}%, rgba(230,134,77,${0.26 * intensity * warm}) 0%, rgba(230,134,77,0) 70%),
             linear-gradient(180deg, ${C.navy} 0%, ${C.navy2} 55%, ${C.navy} 100%)`,
        }}
      />
      <Grain />
      <AbsoluteFill style={{ background: "radial-gradient(120% 80% at 50% 50%, rgba(0,0,0,0) 55%, rgba(0,0,0,0.55) 100%)" }} />
    </AbsoluteFill>
  );
};

const Grain: React.FC = () => (
  <AbsoluteFill style={{ opacity: 0.07, mixBlendMode: "overlay" }}>
    <svg width="100%" height="100%">
      <filter id="grain">
        <feTurbulence type="fractalNoise" baseFrequency="0.9" numOctaves="2" seed="7" stitchTiles="stitch" />
        <feColorMatrix type="saturate" values="0" />
      </filter>
      <rect width="100%" height="100%" filter="url(#grain)" />
    </svg>
  </AbsoluteFill>
);

// ---------------------------------------------------------------------------
// Kinetic type: words rise out of a mask, staggered; exit lifts and fades.
// ---------------------------------------------------------------------------
type Word = { text: string; color?: string };
export const Kinetic: React.FC<{
  lines: (string | Word[])[];
  start: number; // frame the first word starts
  end?: number; // frame the exit starts
  size: number;
  weight?: number;
  color?: string;
  lineHeight?: number;
  stagger?: number;
  align?: "center" | "left";
  font?: string;
  tracking?: number;
  style?: React.CSSProperties;
}> = ({ lines, start, end = 99999, size, weight = 800, color = C.white, lineHeight = 1.04, stagger = 3, align = "center", font = MANROPE, tracking = -0.035, style }) => {
  const f = useCurrentFrame();
  let k = 0;
  const exit = prog(f, end, end + 10, easeInOut);
  return (
    <div style={{ fontFamily: font, fontWeight: weight, fontSize: size, lineHeight, letterSpacing: `${tracking}em`, color, textAlign: align, ...style }}>
      {lines.map((line, li) => {
        const words: Word[] = typeof line === "string" ? line.split(" ").map((w) => ({ text: w })) : line;
        return (
          <div key={li} style={{ display: "flex", flexWrap: "wrap", justifyContent: align === "center" ? "center" : "flex-start", columnGap: size * 0.26 }}>
            {words.map((w, wi) => {
              const s = start + k++ * stagger;
              const p = prog(f, s, s + 16);
              return (
                <span key={wi} style={{ display: "inline-block", overflow: "hidden", paddingBottom: size * 0.12, marginBottom: -size * 0.12 }}>
                  <span
                    style={{
                      display: "inline-block",
                      transform: `translateY(${(1 - p) * 105 - exit * 40}%)`,
                      opacity: Math.min(p * 1.4, 1) * (1 - exit),
                      filter: `blur(${(1 - p) * 6 + exit * 8}px)`,
                      color: w.color ?? color,
                    }}
                  >
                    {w.text}
                  </span>
                </span>
              );
            })}
          </div>
        );
      })}
    </div>
  );
};

/** Small uppercase label ("01  HISTORY"). */
export const Kicker: React.FC<{ num?: string; text: string; start: number; end?: number; color?: string }> = ({ num, text, start, end = 99999, color = C.tealLight }) => {
  const f = useCurrentFrame();
  const p = prog(f, start, start + 14);
  const x = prog(f, end, end + 10, easeInOut);
  return (
    <div
      style={{
        fontFamily: MANROPE, fontWeight: 700, fontSize: 30, letterSpacing: "0.22em", color,
        display: "flex", alignItems: "center", justifyContent: "center", gap: 18,
        opacity: p * (1 - x), transform: `translateY(${(1 - p) * 14 - x * 10}px)`,
      }}
    >
      {num && <span style={{ color: C.orange }}>{num}</span>}
      {num && <span style={{ width: 46 * p, height: 2, background: "rgba(255,255,255,0.35)" }} />}
      <span>{text}</span>
    </div>
  );
};

// ---------------------------------------------------------------------------
// Phone with real screen recordings + a "camera" that pushes into regions.
// Screen coordinates are iOS points (402 × 874) — the recording's own space.
// ---------------------------------------------------------------------------
export const SCREEN_W = 402;
export const SCREEN_H = 874;

export type Shot = { src: string; from: number; to: number; startAt: number; rate?: number };
export type Cam = { f: number; s: number; x: number; y: number; cy?: number }; // scale, focus point in screen pts, canvas y for that point
export type Tap = { f: number; x: number; y: number };
export type Mark = { from: number; to: number; x: number; y: number; w: number; h: number };

export const Phone: React.FC<{
  width: number; // device width in px at scale 1
  shots: Shot[];
  cams: Cam[];
  taps?: Tap[];
  marks?: Mark[];
  cx?: number; // canvas centre for the focus point
  cy?: number;
  enter?: number; // frame the phone rises in
  exit?: number; // frame the phone drops out
}> = ({ width, shots, cams, taps = [], marks = [], cx = 540, cy = 1060, enter = -100, exit = 99999 }) => {
  const f = useCurrentFrame();
  const bezel = width * 0.035;
  const screenW = width - bezel * 2;
  const k = screenW / SCREEN_W; // px per point at scale 1
  const screenH = SCREEN_H * k;
  const height = screenH + bezel * 2;

  // camera interpolation (eased between keyframes)
  let cam = cams[0];
  for (let i = 0; i < cams.length - 1; i++) {
    const a = cams[i], b = cams[i + 1];
    if (f >= a.f && f <= b.f) {
      const p = interpolate(f, [a.f, b.f], [0, 1], { ...clamp, easing: easeInOut });
      const acy = a.cy ?? cy, bcy = b.cy ?? cy;
      cam = { f, s: a.s + (b.s - a.s) * p, x: a.x + (b.x - a.x) * p, y: a.y + (b.y - a.y) * p, cy: acy + (bcy - acy) * p };
    } else if (f > b.f) cam = b;
  }
  // focus point in device-local px (from device top-left)
  const fx = bezel + cam.x * k, fy = bezel + cam.y * k;
  const camY = cam.cy ?? cy;
  const inP = prog(f, enter, enter + 22);
  const outP = prog(f, exit, exit + 14, easeInOut);
  const lift = (1 - inP) * 900 + outP * 1000;
  const floatY = Math.sin(f / 30 * 1.1) * 6;

  return (
    <div
      style={{
        position: "absolute", left: 0, top: 0, width, height,
        transformOrigin: "0 0",
        transform: `translate(${cx - fx * cam.s}px, ${camY - fy * cam.s + lift + floatY}px) scale(${cam.s})`,
        opacity: 1 - outP,
      }}
    >
      {/* soft brand glow behind the device */}
      <div style={{ position: "absolute", inset: -width * 0.25, background: `radial-gradient(50% 50% at 50% 50%, rgba(65,146,164,0.35), rgba(65,146,164,0) 70%)`, filter: "blur(10px)" }} />
      {/* titanium frame */}
      <div
        style={{
          position: "absolute", inset: 0, borderRadius: width * 0.165,
          background: "linear-gradient(145deg, #3a4150 0%, #12161e 40%, #262c38 70%, #0b0e14 100%)",
          boxShadow: `0 ${width * 0.08}px ${width * 0.2}px rgba(0,0,0,0.55), inset 0 0 0 ${width * 0.004}px rgba(255,255,255,0.18)`,
        }}
      />
      <div style={{ position: "absolute", inset: bezel * 0.45, borderRadius: width * 0.15, background: "#000" }} />
      {/* screen */}
      <div style={{ position: "absolute", left: bezel, top: bezel, width: screenW, height: screenH, borderRadius: width * 0.125, overflow: "hidden", background: C.cream }}>
        {shots.map((s, i) => (
          <Sequence key={i} from={s.from} durationInFrames={s.to - s.from + (i < shots.length - 1 ? 5 : 0)} layout="none">
            <ShotLayer shot={s} w={screenW} h={screenH} />
          </Sequence>
        ))}
        {taps.map((t, i) => (
          <TapRipple key={i} tap={t} k={k} f={f} />
        ))}
        {marks.map((m, i) => {
          const p = prog(f, m.from, m.from + 10) * (1 - prog(f, m.to - 6, m.to));
          if (p <= 0) return null;
          return (
            <div key={`m${i}`} style={{ position: "absolute", left: m.x * k, top: m.y * k, width: m.w * k * (0.96 + 0.04 * p), height: m.h * k, borderRadius: 10 * k,
              border: `${1.6 * k}px solid rgba(230,134,77,${0.95 * p})`, background: `rgba(230,134,77,${0.12 * p})`, boxShadow: `0 0 ${18 * k}px rgba(230,134,77,${0.35 * p})` }} />
          );
        })}
      </div>
    </div>
  );
};

const ShotLayer: React.FC<{ shot: Shot; w: number; h: number }> = ({ shot, w, h }) => {
  // Local frame (inside the shot's Sequence). A 4-frame dissolve on entry: the
  // screens share one palette, so it reads as a clean cut without a hard pop.
  const f = useCurrentFrame();
  const o = interpolate(f, [0, 4], [0, 1], clamp);
  return (
    <AbsoluteFill style={{ opacity: o }}>
      <OffthreadVideo
        src={staticFile(`app/${shot.src}.mp4`)}
        startFrom={Math.round(shot.startAt * 30)}
        playbackRate={shot.rate ?? 1}
        muted
        style={{ width: w, height: h, objectFit: "cover" }}
      />
    </AbsoluteFill>
  );
};

const TapRipple: React.FC<{ tap: Tap; k: number; f: number }> = ({ tap, k, f }) => {
  const p = interpolate(f, [tap.f - 4, tap.f + 14], [0, 1], clamp);
  if (p <= 0 || p >= 1) return null;
  const press = interpolate(f, [tap.f - 4, tap.f, tap.f + 6], [0, 1, 0], clamp);
  const r = 18 + p * 46;
  return (
    <>
      <div style={{ position: "absolute", left: tap.x * k - r * k / 2, top: tap.y * k - r * k / 2, width: r * k, height: r * k, borderRadius: "50%", border: `${2.5 * k}px solid rgba(230,134,77,${0.9 * (1 - p)})` }} />
      <div style={{ position: "absolute", left: tap.x * k - 14 * k, top: tap.y * k - 14 * k, width: 28 * k, height: 28 * k, borderRadius: "50%", background: `rgba(230,134,77,${0.45 * press})` }} />
    </>
  );
};

export const AppIcon: React.FC<{ size: number; style?: React.CSSProperties }> = ({ size, style }) => (
  <Img src={staticFile("brand/app-icon.png")} style={{ width: size, height: size, borderRadius: size * 0.225, boxShadow: `0 ${size * 0.12}px ${size * 0.35}px rgba(0,0,0,0.5), 0 0 ${size * 0.5}px rgba(65,146,164,0.35)`, ...style }} />
);
