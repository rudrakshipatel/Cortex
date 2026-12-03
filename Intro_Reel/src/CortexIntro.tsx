import React from "react";
import { AbsoluteFill, Audio, interpolate, OffthreadVideo, Sequence, staticFile, useCurrentFrame } from "remotion";
import { RiveMascot } from "./components/RiveMascot";
import { AppIcon, Backdrop, C, clamp, ease, easeInOut, Kicker, Kinetic, NUNITO, MANROPE, Phone, prog } from "./components/kit";
import TL from "./timeline.json";

// Editable copy -------------------------------------------------------------
export const COPY = {
  hookCaption: "“My 2-year-old son's eyes and feet have been puffy…”",
  hookQuestion: ["What do you", "ask first?"],
  problemA: ["Textbooks hand you", "the diagnosis."],
  problemB: ["Patients make you", "find it."],
  revealSub: "AI CLINICAL SIMULATION",
  tagline: ["Patient before", "patients."],
  subTagline: "Solve cases clinically.",
  cta: "Download free on the App Store",
  ctaSub: "Cortex – Solve Clinical Cases",
};

// Voice-mode footage (a real iPhone screen recording with audio). Until it is
// dropped in, the voice beat shows the encounter's real mic control instead.
// To enable: run tools/prep-voice.sh <recording>, then set hasFootage: true.
export const VOICE = {
  hasFootage: true,
  startAt: 0, // seconds into public/app/voice.mp4 where the beat should start
};

const F = (s: number) => Math.round(s * TL.fps);
const S = TL.scenes as unknown as Record<string, [number, number]>;
const at = (k: string) => F(S[k][0]);
const len = (k: string) => F(S[k][1] - S[k][0]);

// A region of a screen recording, cropped and scaled (source px of 1206×2622).
const Crop: React.FC<{ src: string; startAt: number; x: number; y: number; w: number; h: number; outW: number; style?: React.CSSProperties; radius?: number }> = ({ src, startAt, x, y, w, h, outW, style, radius = 0 }) => {
  const s = outW / w;
  return (
    <div style={{ width: outW, height: h * s, overflow: "hidden", position: "relative", borderRadius: radius, ...style }}>
      <OffthreadVideo
        src={staticFile(`app/${src}.mp4`)}
        startFrom={Math.round(startAt * 30)}
        muted
        style={{ position: "absolute", width: 1206 * s, height: 2622 * s, left: -x * s, top: -y * s, maxWidth: "none" }}
      />
    </div>
  );
};

// ---------------------------------------------------------------------------
// 1 · HOOK — a real case, live: the monitor from an actual Cortex encounter.
// ---------------------------------------------------------------------------
const Hook: React.FC = () => {
  const f = useCurrentFrame();
  const appear = prog(f, -6, 6);
  const dim = prog(f, 52, 66, easeInOut);
  const zoom = interpolate(f, [0, 120], [1.08, 1.0], { ...clamp, easing: ease });
  const out = prog(f, 112, 120, easeInOut);
  return (
    <AbsoluteFill>
      <AbsoluteFill style={{ alignItems: "center", justifyContent: "center" }}>
        <div style={{ transform: `scale(${zoom * (1 - out * 0.04)})`, opacity: appear * (1 - dim * 0.78) * (1 - out), filter: `blur(${dim * 7}px)` }}>
          <Crop src="monitor" startAt={2.4} x={48} y={519} w={1110} h={990} outW={800} radius={30} style={{ boxShadow: "0 40px 120px rgba(0,0,0,0.6), 0 0 0 2px rgba(255,255,255,0.06)" }} />
        </div>
      </AbsoluteFill>
      {/* the patient's own words, from the case */}
      <div style={{ position: "absolute", top: 300, left: 70, right: 70, textAlign: "center", opacity: prog(f, 6, 20) * (1 - dim), transform: `translateY(${(1 - prog(f, 6, 20)) * 16}px)` }}>
        <div style={{ fontFamily: MANROPE, fontWeight: 700, fontSize: 30, letterSpacing: "0.22em", color: C.orange, marginBottom: 18 }}>LIVE CASE · LEO, 2</div>
        <div style={{ fontFamily: MANROPE, fontWeight: 600, fontSize: 46, lineHeight: 1.25, color: C.white }}>{COPY.hookCaption}</div>
      </div>
      <AbsoluteFill style={{ alignItems: "center", justifyContent: "center" }}>
        <Kinetic lines={[COPY.hookQuestion[0], [{ text: "ask" }, { text: "first?", color: C.orange }]]} start={58} end={110} size={132} stagger={4} />
      </AbsoluteFill>
    </AbsoluteFill>
  );
};

// ---------------------------------------------------------------------------
// 2 · PROBLEM — theory vs. the patient in front of you.
// ---------------------------------------------------------------------------
const PageLines: React.FC<{ o: number }> = ({ o }) => {
  const f = useCurrentFrame();
  return (
    <AbsoluteFill style={{ opacity: o, alignItems: "center", justifyContent: "center" }}>
      <div style={{ transform: `translateY(${-f * 0.6}px) rotate(-4deg)`, display: "flex", flexDirection: "column", gap: 26, width: 760 }}>
        {Array.from({ length: 34 }).map((_, i) => (
          <div key={i} style={{ height: 10, borderRadius: 5, width: `${55 + ((i * 37) % 45)}%`, background: "rgba(255,255,255,0.055)" }} />
        ))}
      </div>
    </AbsoluteFill>
  );
};

const Problem: React.FC = () => {
  const f = useCurrentFrame();
  const aOut = prog(f, 66, 76, easeInOut);
  const bIn = prog(f, 74, 94);
  const bOut = prog(f, 140, 150, easeInOut);
  return (
    <AbsoluteFill>
      <PageLines o={prog(f, 0, 20) * (1 - aOut)} />
      <AbsoluteFill style={{ alignItems: "center", justifyContent: "center" }}>
        <Kinetic lines={COPY.problemA} start={4} end={64} size={104} />
      </AbsoluteFill>
      {/* the patient — a real Cortex AI patient, blinking */}
      <AbsoluteFill style={{ alignItems: "center" }}>
        <div style={{ position: "absolute", top: 520, textAlign: "center" }}>
          <Kinetic lines={[COPY.problemB[0], [{ text: "find" , color: C.orange }, { text: "it.", color: C.orange }]]} start={78} end={138} size={104} />
        </div>
        <div style={{ position: "absolute", top: 860, opacity: bIn * (1 - bOut), transform: `scale(${0.9 + bIn * 0.1}) translateY(${(1 - bIn) * 40}px)` }}>
          <div style={{ width: 430, height: 430, borderRadius: "50%", overflow: "hidden", background: C.cream, boxShadow: `0 0 0 6px rgba(124,199,214,0.25), 0 30px 90px rgba(0,0,0,0.5), 0 0 120px rgba(65,146,164,0.35)` }}>
            <Crop src="encounter" startAt={2.0} x={300} y={560} w={606} h={606} outW={430} />
          </div>
          <div style={{ display: "flex", justifyContent: "center", marginTop: 26 }}>
            <div style={{ fontFamily: MANROPE, fontWeight: 700, fontSize: 26, letterSpacing: "0.2em", color: C.white, background: "rgba(207,92,77,0.9)", padding: "8px 20px", borderRadius: 99 }}>● LIVE</div>
          </div>
        </div>
      </AbsoluteFill>
    </AbsoluteFill>
  );
};

// ---------------------------------------------------------------------------
// 3 · REVEAL — the drop. Icon, wordmark, Dr. Vix.
// ---------------------------------------------------------------------------
const Rings: React.FC<{ cx: number; cy: number; start: number }> = ({ cx, cy, start }) => {
  const f = useCurrentFrame();
  return (
    <>
      {[0, 7].map((d) => {
        const p = prog(f, start + d, start + d + 40);
        if (p <= 0 || p >= 1) return null;
        const r = 160 + p * 520;
        return <div key={d} style={{ position: "absolute", left: cx - r, top: cy - r, width: r * 2, height: r * 2, borderRadius: "50%", border: `3px solid rgba(124,199,214,${0.55 * (1 - p)})` }} />;
      })}
    </>
  );
};

const Wordmark: React.FC<{ start: number; size: number }> = ({ start, size }) => {
  const f = useCurrentFrame();
  return (
    <div style={{ fontFamily: NUNITO, fontWeight: 900, fontSize: size, letterSpacing: "-0.02em", color: C.white, display: "flex", justifyContent: "center", lineHeight: 1 }}>
      {"Cortex".split("").map((ch, i) => {
        const p = prog(f, start + i * 2, start + i * 2 + 16);
        return (
          <span key={i} style={{ display: "inline-block", transform: `translateY(${(1 - p) * 60}px)`, opacity: p, filter: `blur(${(1 - p) * 8}px)` }}>
            {ch}
          </span>
        );
      })}
    </div>
  );
};

const Reveal: React.FC = () => {
  const f = useCurrentFrame();
  const flash = interpolate(f, [0, 2, 9], [0, 0.2, 0], clamp);
  const icon = prog(f, 0, 22);
  const out = prog(f, 80, 90, easeInOut);
  const mascot = prog(f, 16, 34);
  return (
    <AbsoluteFill style={{ opacity: 1 - out, transform: `scale(${1 - out * 0.05})` }}>
      <Rings cx={540} cy={600} start={0} />
      <div style={{ position: "absolute", left: 540 - 150, top: 450, transform: `scale(${0.55 + icon * 0.45})`, opacity: icon }}>
        <AppIcon size={300} />
      </div>
      <div style={{ position: "absolute", top: 800, left: 0, right: 0 }}>
        <Wordmark start={6} size={186} />
      </div>
      <div style={{ position: "absolute", top: 1010, left: 0, right: 0, textAlign: "center", fontFamily: MANROPE, fontWeight: 700, fontSize: 38, letterSpacing: "0.24em", color: C.tealLight, opacity: prog(f, 16, 30), transform: `translateY(${(1 - prog(f, 16, 30)) * 14}px)` }}>
        {COPY.revealSub}
      </div>
      <div style={{ position: "absolute", left: 540 - 210, top: 1110, opacity: mascot, transform: `translateY(${(1 - mascot) * 70}px) scale(${0.8 + mascot * 0.2})` }}>
        <RiveMascot file="Doctor_Wave.riv" size={420} startFrame={16} />
      </div>
      <AbsoluteFill style={{ background: C.tealLight, opacity: flash, mixBlendMode: "screen" }} />
    </AbsoluteFill>
  );
};

// ---------------------------------------------------------------------------
// 4 · DEMO — one continuous phone, real recordings, four beats.
// ---------------------------------------------------------------------------
const T = (t: string) => ({ text: t, color: C.tealLight });
type Line = string | { text: string; color?: string }[];

// Demo-local frame offsets for each beat (the demo starts at scenes.talk).
const D0 = F(S.talk[0]);
const d = (k: string) => F(S[k][0]) - D0;
const de = (k: string) => F(S[k][1]) - D0;

const BEATS: { k: string; num: string; kicker: string; lines: Line[] }[] = [
  { k: "talk", num: "01", kicker: "TAKE A HISTORY", lines: ["Talk to your", [T("AI"), T("patient.")]] },
  { k: "voice", num: "02", kicker: "VOICE MODE", lines: ["Or just", [T("speak.")]] },
  { k: "work", num: "03", kicker: "EXAMINE & INVESTIGATE", lines: ["Order the", [T("right"), T("tests.")]] },
  { k: "treat", num: "04", kicker: "TREAT", lines: ["Write the", [T("prescription.")]] },
  { k: "score", num: "05", kicker: "DEBRIEF", lines: ["Scored like a", [T("real"), T("encounter.")]] },
  { k: "practice", num: "06", kicker: "PRACTICE MODE", lines: ["Plus a full", [T("case"), T("library.")]] },
];

// Captions for the voice beat (the app's own transcript of the exchange), so the
// moment reads with the sound off. Times are seconds into public/app/voice.mp4.
const VOICE_LINES = [
  { from: 0.1, to: 2.3, who: "You", icon: "🎙", text: "What medications are you taking?" },
  { from: 2.6, to: 7.0, who: "Eleanor Cole", icon: "🔊", text: "I take Amlodipine 10mg every day for high blood pressure." },
];
const VoiceCaptions: React.FC<{ from: number }> = ({ from }) => {
  const f = useCurrentFrame() - from;
  return (
    <>
      {VOICE_LINES.map((l, i) => {
        const a = l.from * 30, b = l.to * 30;
        const p = prog(f, a, a + 10) * (1 - prog(f, b - 8, b));
        if (p <= 0) return null;
        return (
          <div key={i} style={{ position: "absolute", left: 140, right: 140, top: 1300, display: "flex", justifyContent: "center", opacity: p, transform: `translateY(${(1 - p) * 18}px)` }}>
            <div style={{ background: "rgba(8,17,31,0.86)", border: "1px solid rgba(124,199,214,0.35)", borderRadius: 28, padding: "20px 28px", boxShadow: "0 20px 60px rgba(0,0,0,0.45)", fontFamily: MANROPE }}>
              <div style={{ fontSize: 24, fontWeight: 700, letterSpacing: "0.16em", color: i === 0 ? C.orange : C.tealLight, marginBottom: 8 }}>{l.icon}  {l.who.toUpperCase()}</div>
              <div style={{ fontSize: 40, fontWeight: 700, lineHeight: 1.22, color: C.white }}>“{l.text}”</div>
            </div>
          </div>
        );
      })}
    </>
  );
};

const MASK = "linear-gradient(180deg, transparent 0px, transparent 490px, black 600px, black 100%)";

const Demo: React.FC = () => {
  const total = de("practice");
  const v = d("voice"), w = d("work"), t = d("treat"), sc = d("score"), p = d("practice");
  const voiceShots = VOICE.hasFootage
    ? [{ src: "voice", from: v, to: w, startAt: VOICE.startAt }]
    : [{ src: "enc2", from: v, to: w, startAt: 4.0 }];
  return (
    <AbsoluteFill>
      {/* the device lives below the headline band: a soft mask keeps titles clean at every zoom */}
      <AbsoluteFill style={{ WebkitMaskImage: MASK, maskImage: MASK }}>
        <Phone
          width={600}
          enter={-6}
          exit={total - 14}
          cy={1110}
          shots={[
            // 01 history — encounter, then a real typed question + AI reply
            { src: "enc2", from: 0, to: 45, startAt: 1.0 },
            { src: "qa2", from: 45, to: v, startAt: 6.6 },
            // 02 voice
            ...voiceShots,
            // 03 examine & investigate: Perform → order ECG + CXR → chart
            { src: "perform", from: w, to: w + 25, startAt: 0.8 },
            { src: "imaging2", from: w + 25, to: w + 65, startAt: 3.6 },
            { src: "chart2", from: w + 65, to: t, startAt: 7.0 },
            // 04 treat: real prescription form → order sent
            { src: "treat2", from: t, to: t + 55, startAt: 4.25, rate: 1.5 },
            { src: "treat2", from: t + 55, to: sc, startAt: 18.83 },
            // 06 debrief
            { src: "debrief2", from: sc, to: p, startAt: 9.5 },
            // 07 practice mode
            { src: "practicelist", from: p, to: p + 30, startAt: 15.5 },
            { src: "practiceres", from: p + 30, to: p + 60, startAt: 5.2 },
            { src: "practiceout", from: p + 60, to: total, startAt: 1.0 },
          ]}
          cams={[
            { f: 0, s: 0.84, x: 201, y: 437, cy: 1110 },
            { f: 22, s: 0.84, x: 201, y: 437, cy: 1110 },
            { f: 40, s: 1.0, x: 201, y: 330, cy: 1060 },
            { f: 46, s: 1.0, x: 201, y: 250, cy: 1060 },
            { f: 66, s: 1.6, x: 190, y: 200, cy: 1150 },
            { f: v, s: 1.6, x: 190, y: 200, cy: 1150 },
            // voice — whole device, then push to the mic control
            { f: v + 10, s: 1.05, x: 201, y: 400, cy: 1010 },
            { f: v + 150, s: 1.15, x: 201, y: 430, cy: 1000 },
            { f: w, s: 1.15, x: 201, y: 430, cy: 1000 },
            // investigate
            { f: w + 8, s: 1.0, x: 201, y: 440, cy: 1110 },
            { f: w + 25, s: 1.0, x: 201, y: 440, cy: 1110 },
            { f: w + 33, s: 1.3, x: 201, y: 450, cy: 1080 },
            { f: w + 65, s: 1.3, x: 201, y: 450, cy: 1080 },
            { f: w + 75, s: 1.5, x: 201, y: 380, cy: 1080 },
            { f: t, s: 1.5, x: 201, y: 380, cy: 1080 },
            // treat — read-back line + route/frequency chips
            { f: t + 8, s: 1.35, x: 201, y: 340, cy: 1080 },
            { f: t + 55, s: 1.35, x: 201, y: 340, cy: 1080 },
            { f: t + 62, s: 1.3, x: 201, y: 560, cy: 1080 },
            { f: sc, s: 1.3, x: 201, y: 560, cy: 1080 },
            // debrief
            { f: sc + 8, s: 1.1, x: 201, y: 330, cy: 1090 },
            { f: sc + 40, s: 1.1, x: 201, y: 330, cy: 1090 },
            { f: sc + 58, s: 1.45, x: 201, y: 290, cy: 1080 },
            { f: sc + 80, s: 1.45, x: 201, y: 290, cy: 1080 },
            { f: sc + 100, s: 1.5, x: 201, y: 600, cy: 1060 },
            { f: p, s: 1.5, x: 201, y: 600, cy: 1060 },
            // practice
            { f: p + 8, s: 0.95, x: 201, y: 437, cy: 1100 },
            { f: total, s: 0.95, x: 201, y: 437, cy: 1100 },
          ]}
          marks={[
            { from: 82, to: v, x: 8, y: 186, w: 386, h: 38 }, // the patient's reply
            { from: w + 72, to: t, x: 8, y: 318, w: 386, h: 128 }, // 12-lead ECG — ABNORMAL
            { from: t + 12, to: t + 55, x: 12, y: 152, w: 378, h: 70 }, // prescription read-back
          ]}
          taps={[
            ...(VOICE.hasFootage ? [] : [{ f: v + 75, x: 364, y: 727 }]), // mic
            { f: w + 15, x: 295, y: 284 }, // Order
            { f: w + 45, x: 150, y: 724 }, // Chest X-ray
            { f: t + 15, x: 82, y: 447 }, // PO
            { f: t + 45, x: 220, y: 558 }, // TDS
            { f: t + 60, x: 200, y: 747 }, // Place order
          ]}
        />
      </AbsoluteFill>
      {VOICE.hasFootage && <VoiceCaptions from={v} />}
      {BEATS.map((b) => (
        <React.Fragment key={b.num}>
          <div style={{ position: "absolute", top: 262, left: 0, right: 0 }}>
            <Kicker num={b.num} text={b.kicker} start={d(b.k) + 4} end={de(b.k) - 12} />
          </div>
          <div style={{ position: "absolute", top: 318, left: 60, right: 60 }}>
            <Kinetic lines={b.lines} start={d(b.k) + 8} end={de(b.k) - 12} size={84} stagger={3} />
          </div>
        </React.Fragment>
      ))}
    </AbsoluteFill>
  );
};

// ---------------------------------------------------------------------------
// 5 · POSITIONING — the line we want remembered.
// ---------------------------------------------------------------------------
const Positioning: React.FC = () => {
  const f = useCurrentFrame();
  const mascot = prog(f, 54, 74);
  const out = prog(f, 112, 120, easeInOut);
  return (
    <AbsoluteFill style={{ opacity: 1 - out }}>
      <div style={{ position: "absolute", top: 520, left: 40, right: 40 }}>
        <Kinetic lines={[COPY.tagline[0], [{ text: "patients.", color: C.orange }]]} start={3} size={148} stagger={5} lineHeight={1.0} />
      </div>
      <div style={{ position: "absolute", top: 905, left: 0, right: 0, textAlign: "center", fontFamily: MANROPE, fontWeight: 700, fontSize: 54, color: C.tealLight, letterSpacing: "-0.01em", opacity: prog(f, 48, 64), transform: `translateY(${(1 - prog(f, 48, 64)) * 18}px)` }}>
        {COPY.subTagline}
      </div>
      <div style={{ position: "absolute", left: 540 - 200, top: 1080, opacity: mascot, transform: `translateY(${(1 - mascot) * 80}px) scale(${0.8 + mascot * 0.2})` }}>
        <RiveMascot file="Doctor_Thinking.riv" size={400} startFrame={54} />
      </div>
    </AbsoluteFill>
  );
};

// ---------------------------------------------------------------------------
// 6 · CLOSE — logo hit + call to action.
// ---------------------------------------------------------------------------
const Close: React.FC = () => {
  const f = useCurrentFrame();
  const flash = interpolate(f, [0, 2, 10], [0, 0.18, 0], clamp);
  const icon = prog(f, 0, 20);
  const cta = prog(f, 36, 54);
  const mascot = prog(f, 24, 44);
  return (
    <AbsoluteFill>
      <Rings cx={540} cy={560} start={0} />
      <div style={{ position: "absolute", left: 540 - 125, top: 435, transform: `scale(${0.6 + icon * 0.4})`, opacity: icon }}>
        <AppIcon size={250} />
      </div>
      <div style={{ position: "absolute", top: 735, left: 0, right: 0 }}>
        <Wordmark start={5} size={160} />
      </div>
      <div style={{ position: "absolute", top: 960, left: 0, right: 0, display: "flex", justifyContent: "center", opacity: cta, transform: `translateY(${(1 - cta) * 24}px) scale(${0.94 + cta * 0.06})` }}>
        <div style={{ fontFamily: MANROPE, fontWeight: 800, fontSize: 46, color: C.white, padding: "30px 58px", borderRadius: 999, background: `linear-gradient(180deg, ${C.orangeLight} 0%, ${C.orange} 55%, #D2733B 100%)`, boxShadow: "0 18px 50px rgba(230,134,77,0.45), inset 0 2px 0 rgba(255,255,255,0.35)" }}>
          {COPY.cta}
        </div>
      </div>
      <div style={{ position: "absolute", top: 1105, left: 0, right: 0, textAlign: "center", fontFamily: MANROPE, fontWeight: 600, fontSize: 36, color: C.muted, letterSpacing: "0.02em", opacity: prog(f, 46, 60) }}>
        {COPY.ctaSub}
      </div>
      <div style={{ position: "absolute", left: 540 - 165, top: 1190, opacity: mascot, transform: `translateY(${(1 - mascot) * 60}px) scale(${0.8 + mascot * 0.2})` }}>
        <RiveMascot file="Doctor_Idea.riv" size={330} startFrame={24} />
      </div>
      <AbsoluteFill style={{ background: C.tealLight, opacity: flash, mixBlendMode: "screen" }} />
    </AbsoluteFill>
  );
};

// ---------------------------------------------------------------------------
export const CortexIntro: React.FC = () => {
  const f = useCurrentFrame();
  // backdrop energy follows the music: low in the hook, open after the drop,
  // breathing down for the tagline, back up for the logo
  const intensity = interpolate(
    f,
    [0, at("reveal") - 2, at("reveal"), at("position"), at("position") + 20, at("close"), at("close") + 20],
    [0.55, 0.7, 1.15, 1.0, 0.6, 0.7, 1.1],
    clamp,
  );
  return (
    <AbsoluteFill style={{ background: C.navy }}>
      <Backdrop intensity={intensity} />
      <Sequence from={at("hook")} durationInFrames={len("hook")}><Hook /></Sequence>
      <Sequence from={at("problem")} durationInFrames={len("problem")}><Problem /></Sequence>
      <Sequence from={at("reveal")} durationInFrames={len("reveal")}><Reveal /></Sequence>
      <Sequence from={at("talk")} durationInFrames={F(S.practice[1]) - at("talk")}><Demo /></Sequence>
      {VOICE.hasFootage && (
        <Sequence from={at("voice")} durationInFrames={len("voice")}>
          <Audio src={staticFile("audio/voice.wav")} startFrom={Math.round(VOICE.startAt * 30)} />
        </Sequence>
      )}
      <Sequence from={at("position")} durationInFrames={len("position")}><Positioning /></Sequence>
      <Sequence from={at("close")} durationInFrames={len("close")}><Close /></Sequence>
      <Audio src={staticFile("audio/mix.wav")} />
    </AbsoluteFill>
  );
};
