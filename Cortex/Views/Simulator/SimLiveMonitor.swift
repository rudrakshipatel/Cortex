import SwiftUI

// =============================================================================
// Simulator — animated "Live Monitor", drawn as ECG paper: a cream card with a
// faint tomato millimetre grid, ink ECG, blue pleth and olive respiration traces,
// and the readings in serif numbers underneath. Each trace's label sits on its own
// line above the trace, so labels never collide with the waveform. The traces
// sweep left to right like a bedside monitor and are true to the paper: 25 mm/s
// and 10 mm/mV (one large square = 0.2 s = 0.5 mV); RESP runs at 6.25 mm/s.
// The ECG shows the case's finding in the lead where it is seen (ECGWaveform.swift). The paper stays
// light in dark mode too (it reads as a printed strip).
// =============================================================================

struct SimLiveMonitor: View {
    let vitals: SimVitals
    var ecg = ECGPattern()

    @State private var signal = MonitorSignal()

    private let grid  = CX.tomato
    private let inkC  = CX.inkFixed
    private let paper = Color(hex: 0xFBF4EA)
    private let tempC = Color(hex: 0xB07A1E)

    private var hr: Double { Double(vitals.hr ?? 72) }
    private var rr: Double { Double(vitals.rr ?? 16) }

    var body: some View {
        let frame = signal.frame(for: ecg)
        VStack(spacing: 0) {
            HStack {
                Text(frame.label(ecg.lead)).font(.system(size: 10, weight: .bold)).kerning(1.0)
                    .foregroundStyle(inkC.opacity(0.55))
                Spacer()
                MonitorLivePill()
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 6)

            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                let now = timeline.date.timeIntervalSinceReferenceDate
                VStack(spacing: 0) {
                    lane("ECG", inkC, now, mmPerSecond: 25, height: frame.height, step: 0.5) { t, _ in frame.y(signal.ecg(at: t)) }
                    lane("PLETH", CX.blue, now, mmPerSecond: 25, height: 44, step: 1.5) { t, h in
                        h * (0.90 - 0.72 * signal.pleth(at: t))
                    }
                    lane("RESP", CX.olive, now, mmPerSecond: 6.25, height: 40, step: 1.5) { t, h in
                        h * (0.86 - 0.68 * signal.resp(at: t))
                    }
                }
            }
            .padding(.bottom, 4)
            .background(PaperGrid(color: grid))
            .accessibilityHidden(true)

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
    private func lane(_ label: String, _ color: Color, _ now: Double, mmPerSecond: Double,
                      height: CGFloat, step: CGFloat,
                      y: @escaping (_ time: Double, _ height: CGFloat) -> CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.system(size: 9, weight: .bold)).kerning(0.6).foregroundStyle(grid)
                .padding(.leading, 10).padding(.top, 6)
            MonitorTrace(signal: signal, ecg: ecg, hr: hr, rr: rr, color: color, now: now, mmPerSecond: mmPerSecond, step: step, y: y)
                .frame(height: height)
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
