import SwiftUI

// =============================================================================
// Simulator — animated "Live Monitor", drawn as ECG paper: a cream card with a
// faint tomato millimetre grid, ink ECG, blue pleth and olive respiration traces,
// and the readings in serif numbers underneath. Each trace's label sits on its own
// line above the trace, so labels never collide with the waveform. ECG/Pleth
// scroll at the live heart rate and RESP at the respiratory rate. The paper stays
// light in dark mode too (it reads as a printed strip).
// =============================================================================

struct SimLiveMonitor: View {
    let vitals: SimVitals

    private let grid  = CX.tomato
    private let inkC  = CX.inkFixed
    private let paper = Color(hex: 0xFBF4EA)
    private let tempC = Color(hex: 0xB07A1E)

    private var hr: Double { Double(vitals.hr ?? 72) }
    private var rr: Double { Double(vitals.rr ?? 16) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("LEAD II · 25 mm/s").font(.system(size: 10, weight: .bold)).kerning(1.2)
                    .foregroundStyle(inkC.opacity(0.55))
                Spacer()
                MonitorLivePill()
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 6)

            VStack(spacing: 0) {
                lane("ECG",   inkC,    hr, SimWave.ecg,   height: 58)
                lane("PLETH", CX.blue, hr, SimWave.pleth, height: 44)
                lane("RESP",  CX.olive, rr, SimWave.resp, height: 44)
            }
            .padding(.bottom, 4)
            .background(PaperGrid(color: grid))

            HStack(spacing: 0) {
                num("HR",   vitals.hr.map(String.init) ?? "–",   "bpm",  CX.tomato)
                num("SpO₂", vitals.spo2.map(String.init) ?? "–", "%",    CX.blue)
                num("RR",   vitals.rr.map(String.init) ?? "–",   "/min", CX.olive)
                num("BP",   vitals.bp ?? "–",                    "mmHg", inkC)
                num("T°",   vitals.tempC.map { String(format: "%.1f", $0) } ?? "–", "°C", tempC)
            }
            .padding(.vertical, 12)
            .overlay(alignment: .top) { Rectangle().fill(grid.opacity(0.25)).frame(height: 1) }

        }
        .background(paper, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(grid.opacity(0.25), lineWidth: 1))
        .shadow(color: CX.inkFixed.opacity(0.10), radius: 10, y: 5)
    }

    /// One labelled trace: the label on its own line, the waveform beneath it.
    private func lane(_ label: String, _ color: Color, _ bpm: Double,
                      _ shape: @escaping (Double) -> Double, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.system(size: 9, weight: .bold)).kerning(0.6).foregroundStyle(grid)
                .padding(.leading, 10).padding(.top, 6)
            WaveLane(color: color, bpm: bpm, shape: shape, lineWidth: 2, height: height)
        }
    }

    private func num(_ l: String, _ v: String, _ u: String, _ c: Color) -> some View {
        VStack(spacing: 1) {
            Text(l).font(.system(size: 9, weight: .bold)).kerning(0.8).foregroundStyle(c)
            Text(v).font(.system(size: 22, weight: .semibold, design: .serif)).foregroundStyle(inkC)
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(u).font(.system(size: 8, weight: .medium)).foregroundStyle(inkC.opacity(0.45))
        }.frame(maxWidth: .infinity)
    }
}

/// Small blinking "LIVE" pill.
private struct MonitorLivePill: View {
    @State private var on = true
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(.white).frame(width: 5, height: 5).opacity(on ? 1 : 0.25)
            Text("LIVE").font(.system(size: 9, weight: .heavy)).kerning(1.1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(CX.tomato, in: Capsule())
        .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { on = false } }
    }
}

/// Millimetre ECG-paper grid: faint 1 mm lines, stronger every 5 mm.
private struct PaperGrid: View {
    var color: Color
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 6
            var minor = Path(), major = Path()
            var i = 0
            var x: CGFloat = 0
            while x <= size.width {
                if i % 5 == 0 { major.move(to: .init(x: x, y: 0)); major.addLine(to: .init(x: x, y: size.height)) }
                else { minor.move(to: .init(x: x, y: 0)); minor.addLine(to: .init(x: x, y: size.height)) }
                x += s; i += 1
            }
            i = 0
            var y: CGFloat = 0
            while y <= size.height {
                if i % 5 == 0 { major.move(to: .init(x: 0, y: y)); major.addLine(to: .init(x: size.width, y: y)) }
                else { minor.move(to: .init(x: 0, y: y)); minor.addLine(to: .init(x: size.width, y: y)) }
                y += s; i += 1
            }
            ctx.stroke(minor, with: .color(color.opacity(0.08)), lineWidth: 0.5)
            ctx.stroke(major, with: .color(color.opacity(0.20)), lineWidth: 0.8)
        }
    }
}

// MARK: - One scrolling waveform lane

struct WaveLane: View {
    let color: Color
    let bpm: Double
    let shape: (Double) -> Double
    var lineWidth: CGFloat = 1.8
    var height: CGFloat = 56

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            Canvas { ctx, size in
                let now = timeline.date.timeIntervalSinceReferenceDate
                let cyclesAcross = max(2.0, bpm / 22.0)          // ~beats visible across the lane
                let scroll = now * max(0.2, bpm / 60.0)          // cycles/second
                let midY = size.height * 0.52
                let amp = size.height * 0.38
                var path = Path()
                let steps = max(2, Int(size.width))
                for i in 0...steps {
                    let x = Double(i)
                    var phase = (x / Double(size.width)) * cyclesAcross - scroll
                    phase = phase - floor(phase)                 // wrap to [0,1)
                    let y = midY - shape(phase) * amp
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                    else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(height: height)
        .padding(.horizontal, 4)
    }
}

// MARK: - Waveform shapes (phase 0→1 → amplitude −1…1)

enum SimWave {
    /// A P-QRS-T complex.
    static func ecg(_ p: Double) -> Double {
        switch p {
        case ..<0.10:  return 0.14 * sin(p / 0.10 * .pi)          // P
        case ..<0.17:  return 0
        case ..<0.20:  return -0.18                                // Q
        case ..<0.235: return 1.0                                  // R
        case ..<0.27:  return -0.34                                // S
        case ..<0.45:  return 0
        case ..<0.68:  return 0.26 * sin((p - 0.45) / 0.23 * .pi)  // T
        default:       return 0
        }
    }
    /// Smooth respiratory sine.
    static func resp(_ p: Double) -> Double { sin(p * 2 * .pi) }
    /// Photoplethysmograph pulse: fast upstroke, dicrotic notch, slow decay.
    static func pleth(_ p: Double) -> Double {
        let up = 0.18
        if p < up { return sin(p / up * .pi / 2) }
        let d = (p - up) / (1 - up)
        return cos(d * .pi / 2) * (1 - 0.18 * sin(d * .pi * 3)) * 0.95
    }
}
