import SwiftUI

// =============================================================================
// Simulator — animated ICU "Live Monitor". A self-contained instrument panel: a
// real patient monitor is a dark screen with neon traces, so this panel keeps
// that instrument look (it reads as a device on screen) while the surrounding
// sheet uses the app's light theme. ECG/Pleth scroll at the live heart rate and
// RESP at the respiratory rate, all driven by the current vitals.
// =============================================================================

struct SimLiveMonitor: View {
    let vitals: SimVitals

    // Monitor palette (instrument colours, not app chrome).
    private let screen = Color(red: 0.03, green: 0.04, blue: 0.06)
    private let ecgC   = Color(red: 1.0, green: 0.30, blue: 0.36)
    private let respC  = Color(red: 0.20, green: 0.90, blue: 0.82)
    private let plethC = Color(red: 1.0, green: 0.82, blue: 0.25)
    private let hrC    = Color(red: 0.42, green: 0.92, blue: 0.55)
    private let spo2C  = Color(red: 0.42, green: 0.72, blue: 1.0)
    private let nibpC  = Color(red: 1.0, green: 0.45, blue: 0.70)

    private var hr: Double { Double(vitals.hr ?? 72) }
    private var rr: Double { Double(vitals.rr ?? 16) }

    var body: some View {
        VStack(spacing: 0) {
            header
            WaveLane(color: ecgC, label: "II", bpm: hr, shape: SimWave.ecg)
            lineDivider
            WaveLane(color: respC, label: "RESP", bpm: rr, shape: SimWave.resp)
            lineDivider
            WaveLane(color: plethC, label: "Pleth", bpm: hr, shape: SimWave.pleth)
            vitalsPanel
        }
        .background(screen, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.white.opacity(0.08), lineWidth: 1))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "power").font(.system(size: 12, weight: .bold)).foregroundStyle(hrC)
                .frame(width: 24, height: 24).overlay(Circle().stroke(hrC.opacity(0.5), lineWidth: 1.5))
            Text("ICU Monitor").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            Spacer()
            Circle().fill(hrC).frame(width: 7, height: 7)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color.white.opacity(0.04))
    }

    private var lineDivider: some View { Rectangle().fill(.white.opacity(0.06)).frame(height: 1) }

    private var vitalsPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                monitorVital("ECG", vitals.hr.map(String.init) ?? "–", "bpm", hrC)
                monitorVital("SpO₂", vitals.spo2.map { "\($0)" } ?? "–", "%", spo2C)
                monitorVital("RESP", vitals.rr.map(String.init) ?? "–", "/min", plethC)
                monitorVital("BP", vitals.bp ?? "–", "mmHg", nibpC)
            }
            Rectangle().fill(.white.opacity(0.06)).frame(height: 1)
            // Temp + any scoring the case carries (GCS / BMI / pain).
            HStack(spacing: 0) {
                ForEach(Array(extraVitals.enumerated()), id: \.offset) { _, v in
                    monitorVital(v.label, v.value, v.unit, v.color)
                }
            }
        }
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.03))
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.06)).frame(height: 1) }
    }

    /// Temp is always shown; GCS / BMI / pain appear only when the case provides them.
    private var extraVitals: [(label: String, value: String, unit: String, color: Color)] {
        var out: [(String, String, String, Color)] = []
        out.append(("T°", vitals.tempC.map { String(format: "%.1f", $0) } ?? "–", "°C",
                    Color(red: 0.98, green: 0.72, blue: 0.42)))
        if let g = vitals.gcs {
            let c: Color = g >= 14 ? .green : (g >= 9 ? .orange : .red)
            out.append(("GCS", "\(g)", "/15", c))
        }
        if let b = vitals.bmi {
            out.append(("BMI", String(format: "%.1f", b), "kg/m²", .white.opacity(0.85)))
        }
        if let p = vitals.painScore {
            let c: Color = p <= 3 ? .green : (p <= 6 ? .orange : .red)
            out.append(("PAIN", "\(p)", "/10", c))
        }
        return out
    }

    private func monitorVital(_ label: String, _ value: String, _ unit: String, _ color: Color) -> some View {
        VStack(spacing: 1) {
            Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(color.opacity(0.8))
            Text(value).font(.system(size: 24, weight: .bold)).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(unit).font(.system(size: 8)).foregroundStyle(.white.opacity(0.35))
        }.frame(maxWidth: .infinity)
    }
}

// MARK: - One scrolling waveform lane

private struct WaveLane: View {
    let color: Color
    let label: String
    let bpm: Double
    let shape: (Double) -> Double

    var body: some View {
        TimelineView(.animation) { timeline in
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
                ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
            }
            .overlay(alignment: .topLeading) {
                Text(label).font(.system(size: 9, weight: .bold)).foregroundStyle(color)
                    .padding(.horizontal, 8).padding(.top, 4)
            }
        }
        .frame(height: 56)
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
