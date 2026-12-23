import Foundation

// =============================================================================
// The live monitor's signals: lead II ECG, pulse (pleth) and breathing.
//
// Real units throughout: seconds and millivolts, so the trace lines up with the
// ECG paper behind it (25 mm/s, 10 mm/mV). Beats are scheduled one after another,
// so a change in heart rate only affects beats still to come, an irregular rhythm
// is really irregular, and the pulse follows each heartbeat.
// Foundation only, so it runs in Tests/run_harness.sh.
// =============================================================================

/// How to draw lead II for a case. Sent by the server (`monitor.ecg`);
/// anything missing or unknown is a normal sinus rhythm.
struct ECGPattern: Equatable {
    enum Rhythm: String {
        case sinus, afib, flutter, svt, vt, mobitz1, mobitz2
        case completeBlock = "complete_block"
    }
    enum TWave: String { case peaked, flat, inverted }

    var rhythm: Rhythm = .sinus
    var prMs: Double?
    var qrsMs: Double?
    /// ST shift in mm (0.1 mV). Negative = depression.
    var stMm: Double = 0
    var concaveSt = false
    var prDepressed = false
    var tWave: TWave?
    var lowVoltage = false
    var longQt = false

    init(rhythm: Rhythm = .sinus) { self.rhythm = rhythm }

    init(_ d: [String: Any]?) {
        guard let d else { return }
        func num(_ k: String, _ range: ClosedRange<Double>) -> Double? {
            guard let n = (d[k] as? NSNumber)?.doubleValue, n.isFinite else { return nil }
            return min(max(n, range.lowerBound), range.upperBound)
        }
        rhythm = (d["rhythm"] as? String).flatMap(Rhythm.init(rawValue:)) ?? .sinus
        prMs = num("prMs", 80...400)
        qrsMs = num("qrsMs", 60...200)
        stMm = num("stMm", -4...4) ?? 0
        concaveSt = d["concaveSt"] as? Bool ?? false
        prDepressed = d["prDepressed"] as? Bool ?? false
        tWave = (d["tWave"] as? String).flatMap(TWave.init(rawValue:))
        lowVoltage = d["lowVoltage"] as? Bool ?? false
        longQt = d["longQt"] as? Bool ?? false
    }
}

final class MonitorSignal {
    struct Beat: Equatable {
        var r: Double          // time of the R peak
        var rr: Double         // seconds since the previous beat
        var height: Double     // beat-to-beat QRS size, 1 = usual
        /// The heart rate (as seconds per beat) and P-to-R time when it was made, so
        /// a beat already on screen keeps its shape when the patient's rate changes.
        var mean: Double
        var pOffset: Double
    }
    private struct Breath { var start: Double; var period: Double }

    private(set) var pattern = ECGPattern()
    private(set) var hr = 72.0
    private(set) var rr = 16.0
    private(set) var beats: [Beat] = []
    /// Middle of each P wave.
    private(set) var pWaves: [Double] = []
    private var breaths: [Breath] = []
    private var nextP = 0.0, nextR = 0.0, pIndex = 0
    private var clock = -Double.infinity
    private var rng: UInt64

    /// Everything due within this many seconds is already fixed, so a P wave is
    /// known before it is drawn and nothing on screen ever changes afterwards.
    private let ahead = 1.0

    init(seed: UInt64 = .random(in: 1...UInt64.max)) { rng = max(1, seed) }

    // MARK: Schedule

    /// Keep the signals ready up to `now`, with `history` seconds behind it.
    func advance(to now: Double, history: Double, pattern p: ECGPattern, hr newHR: Double, rr newRR: Double) {
        let restart = p != pattern || now < clock || now - clock > 5 || beats.isEmpty
            || (beats.first.map { $0.r > now - history + 2.5 } ?? true)
        pattern = p
        hr = min(max(newHR, 25), 230)
        rr = min(max(newRR, 4), 70)
        clock = now
        if restart {
            beats = []; pWaves = []; breaths = []; pIndex = 0
            let from = now - history - 3
            nextR = from; nextP = from
        }
        while nextR < now + ahead || nextP < now + ahead { scheduleBeat() }
        while (breaths.last.map { $0.start + $0.period } ?? (now - history - 3)) < now + ahead {
            breaths.append(Breath(start: breaths.last.map { $0.start + $0.period } ?? (now - history - 3),
                                  period: 60 / rr * (1 + 0.04 * gauss())))
        }
        let old = now - history - 4
        beats.removeAll { $0.r < old }
        pWaves.removeAll { $0 < old }
        breaths.removeAll { $0.start + $0.period < old }
    }

    private var meanRR: Double { 60 / hr }

    private func addBeat(at r: Double, height: Double = 1) {
        beats.append(Beat(r: r, rr: beats.last.map { r - $0.r } ?? meanRR, height: height, mean: meanRR, pOffset: pOffset))
    }

    private func scheduleBeat() {
        let m = meanRR
        switch pattern.rhythm {
        case .sinus:
            // A healthy rhythm breathes a little; it is never perfectly even.
            let gap = m * (1 + 0.02 * sin(nextR * 2 * .pi * rr / 60) + 0.006 * gauss())
            nextR += gap
            addBeat(at: nextR)
            pWaves.append(nextR - pOffset)
            nextP = nextR
        case .svt, .vt, .flutter:
            nextR += m * (1 + 0.004 * gauss())
            addBeat(at: nextR)
            nextP = nextR
        case .afib:
            // Every gap is independent of the last: irregularly irregular.
            let gap = min(max(m * exp(0.23 * gauss() - 0.02), max(0.26, 0.58 * m)), 1.75 * m)
            nextR += gap
            addBeat(at: nextR, height: 1 + 0.07 * gauss())
            nextP = nextR
        case .mobitz1, .mobitz2:
            // PR lengthens until a beat is dropped (I), or drops without warning (II).
            let prs: [Double] = pattern.rhythm == .mobitz1 ? [0.18, 0.26, 0.33] : [0.17, 0.17]
            let step = pIndex % (prs.count + 1)
            nextP += m * Double(prs.count) / Double(prs.count + 1)
            pWaves.append(nextP)
            if step < prs.count { addBeat(at: nextP - pHalf + prs[step] + qrsOnset) }
            pIndex += 1
            nextR = nextP
        case .completeBlock:
            // Atria and ventricles each keep their own time.
            if nextP <= nextR { nextP += 60 / max(88, hr * 1.7); pWaves.append(nextP) }
            else { nextR += m; addBeat(at: nextR) }
        }
    }

    // MARK: ECG

    private let pHalf = 0.045
    /// Start of the QRS to the R peak.
    private var qrsOnset: Double { 0.040 * wide }
    private var wide: Double { max(1, (pattern.qrsMs ?? 90) / 90) }
    /// Middle of the P wave to the R peak; the PR interval shortens as the heart speeds up.
    private var pOffset: Double {
        let pr = pattern.prMs.map { $0 / 1000 } ?? min(max(0.16 - (hr - 70) * 0.0005, 0.11), 0.17)
        return pr - pHalf + qrsOnset
    }

    /// Lead II in millivolts.
    func ecg(at t: Double) -> Double {
        let size = pattern.lowVoltage ? 0.42 : 1.0
        var v = 0.0

        for p in pWaves where abs(t - p) < 0.12 { v += 0.13 * size * bump(t - p, 0.021, 0.024) }
        if pattern.prDepressed {
            for b in beats where t < b.r && b.r - t < 0.3 {
                v -= 0.08 * ramp(t, b.r - b.pOffset + 0.03, b.r - b.pOffset + 0.06) * (1 - ramp(t, b.r - 0.022, b.r - 0.006))
            }
        }
        switch pattern.rhythm {
        case .afib:
            // Fine, ever-changing fibrillation of the baseline instead of P waves.
            let swell = 0.75 + 0.25 * sin(t * 2.1)
            v += swell * (0.045 * sin(2 * .pi * 6.1 * t + 1.4 * sin(t * 2.3)) + 0.028 * sin(2 * .pi * 8.7 * t + 1.1 * sin(t * 3.7)))
        case .flutter:
            // Saw-tooth at about 300 a minute, locked to the conducted beats.
            if let b = beats.last(where: { $0.r <= t }) ?? beats.first {
                let next = beats.first(where: { $0.r > t })?.r ?? b.r + b.mean
                let teeth = max(1, (300 / 60 * b.mean).rounded())
                let phase = (t - b.r) / max(0.1, next - b.r) * teeth * 2 * .pi
                v -= 0.15 * (sin(phase) + 0.42 * sin(2 * phase) + 0.18 * sin(3 * phase))
            }
        default: break
        }
        for b in beats where t - b.r < 0.75 && b.r - t < 0.16 { v += size * complex(t - b.r, b) }
        return v + 0.015 * (resp(at: t) - 0.5)
    }

    /// QRS, ST segment and T wave, `x` seconds from the R peak.
    private func complex(_ x: Double, _ b: Beat) -> Double {
        let pace = min(max(cbrt(0.5 * (b.rr + b.mean)), 0.68), 1.15)
        if pattern.rhythm == .vt {
            // Broad complexes running straight into an opposite T wave.
            return 0.95 * bump(x, 0.040, 0.052) - 0.5 * bump(x - 0.19 * pace, 0.055, 0.045)
        }
        let w = wide, broad = w > 1.25
        var v = 0.0
        if broad {
            v += b.height * (0.80 * bump(x + 0.012, 0.016, 0.022) + 0.62 * bump(x - 0.038, 0.020, 0.018))
        } else {
            v += b.height * (-0.08 * bump(x + 0.024, 0.0065, 0.0065) + 1.08 * bump(x, 0.0095, 0.0085) - 0.21 * bump(x - 0.025, 0.008, 0.010))
        }

        let qt = (pattern.longQt ? 0.53 : 0.40) * pace
        let tPeak = qt - qrsOnset - 0.082 * pace
        var tSize = 0.27, left = 0.046 * pace, right = 0.029 * pace
        switch pattern.tWave {
        case .peaked:   tSize = 0.72; left = 0.030 * pace; right = 0.028 * pace
        case .flat:     tSize = 0.07
        case .inverted: tSize = -0.22
        case nil:       if broad { tSize = -0.22 } else if pattern.rhythm == .flutter { tSize = 0.10 } else if pattern.rhythm == .afib { tSize = 0.19 }
        }
        v += tSize * bump(x - tPeak, left, right)

        if pattern.stMm != 0 {
            let level = pattern.stMm * 0.1, j = 0.034 * w
            let on = ramp(x, j - 0.010, j + 0.012)
            // Elevation melts into the T wave; depression returns to the line before it.
            let off = level > 0 ? ramp(x, tPeak - 0.01, tPeak + 0.095 * pace) : ramp(x, tPeak - 0.055 * pace, tPeak + 0.015)
            let along = min(max((x - j) / max(0.02, tPeak - j), 0), 1)
            let shape = pattern.concaveSt ? 0.62 + 0.38 * along * along : 1
            v += level * shape * on * (1 - off)
        }
        return v
    }

    // MARK: Pulse and breathing

    /// Finger pulse, 0…about 1.1. Each wave arrives just after its heartbeat, and a
    /// beat that came early (AF) pushes out a smaller one.
    func pleth(at t: Double) -> Double {
        var v = 0.0
        for b in beats {
            let x = t - b.r - 0.17
            guard x > -0.1, x < 1.4 else { continue }
            let k = min(max(b.mean.squareRoot(), 0.62), 1.1)
            let fill = min(max(1 - 1.1 * (1 - b.rr / b.mean), 0.35), 1.2)
            v += fill * (0.92 * bump(x - 0.13 * k, 0.050 * k, 0.105 * k) + 0.36 * bump(x - 0.38 * k, 0.060 * k, 0.110 * k))
        }
        return v
    }

    /// Chest movement, 0 (out) … 1 (in): in, a longer breath out, a short rest.
    func resp(at t: Double) -> Double {
        guard let b = breaths.last(where: { $0.start <= t }) else { return 0 }
        let p = (t - b.start) / b.period
        if p < 0.38 { return 0.5 - 0.5 * cos(p / 0.38 * .pi) }
        if p < 0.86 { return 0.5 + 0.5 * cos((p - 0.38) / 0.48 * .pi) }
        return 0
    }

    // MARK: Maths

    /// A smooth peak at 0 with its own width on each side.
    private func bump(_ x: Double, _ left: Double, _ right: Double) -> Double {
        let s = x / (x < 0 ? left : right)
        return abs(s) > 4.5 ? 0 : exp(-0.5 * s * s)
    }
    private func ramp(_ x: Double, _ a: Double, _ b: Double) -> Double {
        let u = min(max((x - a) / (b - a), 0), 1)
        return u * u * (3 - 2 * u)
    }
    private func unit() -> Double {
        rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17
        return Double(rng % 1_000_000 + 1) / 1_000_001
    }
    private func gauss() -> Double { (-2 * log(unit())).squareRoot() * cos(2 * .pi * unit()) }
}
