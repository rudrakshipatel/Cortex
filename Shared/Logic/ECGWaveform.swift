import Foundation

// =============================================================================
// The live monitor's signals: one ECG lead, pulse (pleth) and breathing.
//
// Real units throughout: seconds and millivolts, so the trace lines up with the
// ECG paper behind it (25 mm/s, 10 mm/mV). Beats are scheduled one after another,
// so a change in heart rate only affects beats still to come, an irregular rhythm
// is really irregular, and the pulse follows each heartbeat.
// The monitor shows the lead where the case's finding is seen (an anterior STEMI in
// V3, an inferior one in II), so students can read the finding on the strip.
// Foundation only, so it runs in Tests/run_harness.sh.
// Android: lib/models/ecg_signal.dart, compared number by number. Change both.
// =============================================================================

/// What the monitor's ECG shows. The same keys in a case (`truth.monitor_ecg`) and from
/// the server (`monitor.ecg`); anything missing or unknown is normal. The allowed values
/// are also listed in `_shared/simulator/ecg.ts` and the Case Studio's `monitor-ecg.ts`.
struct ECGPattern: Equatable {
    enum Rhythm: String, CaseIterable {
        case sinus, afib, flutter, svt, vt, torsades, vf, junctional, paced, mobitz1, mobitz2
        case completeBlock = "complete_block"
    }
    enum TWave: String, CaseIterable { case upright, inverted, flat, peaked, biphasic }
    enum Sign: String, CaseIterable {
        case qWaves = "q_waves", rbbb, lbbb, lvh, rvh, lowVoltage = "low_voltage", prDepression = "pr_depression"
        case flatP = "flat_p", tallP = "tall_p", deltaWave = "delta_wave", uWave = "u_wave", osbornWave = "osborn_wave"
        case ectopicBeats = "ectopic_beats", electricalAlternans = "electrical_alternans"
    }
    static let leads = ["I", "II", "III", "aVR", "aVL", "aVF", "V1", "V2", "V3", "V4", "V5", "V6"]

    var lead = "II"
    var rhythm: Rhythm = .sinus
    var prMs: Double?
    var qrsMs: Double?
    var qtcMs: Double?
    /// ST shift in mm (0.1 mV). Negative = depression.
    var stMm: Double = 0
    var concaveSt = false
    /// Nil = this lead's usual T wave.
    var tWave: TWave?
    var signs: Set<Sign> = []

    init(rhythm: Rhythm = .sinus) { self.rhythm = rhythm }

    init(_ d: [String: Any]?) {
        guard let d else { return }
        func num(_ k: String, _ range: ClosedRange<Double>) -> Double? {
            guard let n = (d[k] as? NSNumber)?.doubleValue, n.isFinite else { return nil }
            return min(max(n, range.lowerBound), range.upperBound)
        }
        lead = (d["lead"] as? String).flatMap { Self.leads.contains($0) ? $0 : nil } ?? "II"
        rhythm = (d["rhythm"] as? String).flatMap(Rhythm.init(rawValue:)) ?? .sinus
        prMs = num("pr_ms", 80...400)
        qrsMs = num("qrs_ms", 60...200)
        qtcMs = num("qtc_ms", 300...640)
        stMm = num("st_mm", -5...6) ?? 0
        concaveSt = d["st_shape"] as? String == "concave"
        tWave = (d["t_wave"] as? String).flatMap(TWave.init(rawValue:))
        signs = Set((d["signs"] as? [String] ?? []).compactMap(Sign.init(rawValue:)))
    }

    /// Only what differs from normal, for saving in a case.
    var dict: [String: Any] {
        var d: [String: Any] = ["lead": lead, "rhythm": rhythm.rawValue]
        if let prMs { d["pr_ms"] = prMs }
        if let qrsMs { d["qrs_ms"] = qrsMs }
        if let qtcMs { d["qtc_ms"] = qtcMs }
        if stMm != 0 { d["st_mm"] = stMm; if concaveSt { d["st_shape"] = "concave" } }
        if let tWave { d["t_wave"] = tWave.rawValue }
        if !signs.isEmpty { d["signs"] = Sign.allCases.filter(signs.contains).map(\.rawValue) }
        return d
    }

    /// The paper the trace needs: mV above and below the baseline, and mm per mV. Halved
    /// for very tall complexes, as on a real monitor.
    struct Frame: Equatable { var top: Double; var bottom: Double; var gain: Double }
    var frame: Frame {
        let s = MonitorSignal(seed: 1)
        s.advance(to: 100, history: 8, pattern: self, hr: 80, rr: 16)
        let v = (0..<1600).map { s.ecg(at: 100 - Double($0) * 0.005) }
        let top = max(1.35, ((v.max()! + 0.1) * 10).rounded(.up) / 10), bottom = max(0.45, ((0.08 - v.min()!) * 10).rounded(.up) / 10)
        return Frame(top: top, bottom: bottom, gain: top + bottom > 3 ? 5 : 10)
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
        /// An extra beat from the ventricle: early, wide and with little pulse.
        var ectopic = false
    }
    private struct Breath { var start: Double; var period: Double }

    private(set) var pattern = ECGPattern()
    private(set) var hr = 72.0
    private(set) var rr = 16.0
    private(set) var beats: [Beat] = []
    /// Middle of each P wave.
    private(set) var pWaves: [Double] = []
    private var breaths: [Breath] = []
    private var nextP = 0.0, nextR = 0.0, pIndex = 0, beatIndex = 0
    private var clock = -Double.infinity
    private var rng: UInt64

    /// Everything due within this many seconds is already fixed, so a P wave is
    /// known before it is drawn and nothing on screen ever changes afterwards.
    private let ahead = 1.0

    init(seed: UInt64 = .random(in: 1...UInt64.max)) { rng = max(1, seed) }

    /// `pattern.frame`, kept while the pattern is the same.
    func frame(for p: ECGPattern) -> ECGPattern.Frame {
        if let f = framed, f.0 == p { return f.1 }
        let f = p.frame
        framed = (p, f)
        return f
    }
    private var framed: (ECGPattern, ECGPattern.Frame)?

    // MARK: Schedule

    /// Keep the signals ready up to `now`, with `history` seconds behind it.
    func advance(to now: Double, history: Double, pattern p: ECGPattern, hr newHR: Double, rr newRR: Double) {
        let restart = p != pattern || now < clock || now - clock > 5 || beats.isEmpty
            || (beats.first.map { $0.r > now - history + 2.5 } ?? true)
        if p != pattern || qrs.isEmpty { pattern = p; shapeBeats() }
        hr = min(max(newHR, 25), 230)
        rr = min(max(newRR, 4), 70)
        clock = now
        if restart {
            beats = []; pWaves = []; breaths = []; pIndex = 0; beatIndex = 0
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

    private func addBeat(at r: Double, height: Double = 1, ectopic: Bool = false) {
        beatIndex += 1
        let size = pattern.signs.contains(.electricalAlternans) && beatIndex % 2 == 0 ? 0.5 : 1
        beats.append(Beat(r: r, rr: beats.last.map { r - $0.r } ?? meanRR, height: height * size, mean: meanRR, pOffset: pOffset, ectopic: ectopic))
    }

    private func scheduleBeat() {
        let m = meanRR
        // Every fifth beat comes early from the ventricle, followed by a pause.
        var pause = 1.0
        if pattern.signs.contains(.ectopicBeats), pattern.rhythm == .sinus || pattern.rhythm == .afib {
            pIndex += 1
            if pIndex % 5 == 0 {
                nextR += 0.62 * m
                addBeat(at: nextR, ectopic: true)
                nextP = nextR
                return
            }
            if pIndex > 5, pIndex % 5 == 1 { pause = 1.38 }
        }
        switch pattern.rhythm {
        case .sinus:
            // A healthy rhythm breathes a little; it is never perfectly even.
            let gap = pause * m * (1 + 0.02 * sin(nextR * 2 * .pi * rr / 60) + 0.006 * gauss())
            nextR += gap
            addBeat(at: nextR)
            pWaves.append(nextR - pOffset)
            nextP = nextR
        case .svt, .vt, .flutter, .torsades, .vf, .junctional, .paced:
            nextR += m * (1 + 0.004 * gauss())
            addBeat(at: nextR)
            nextP = nextR
        case .afib:
            // Every gap is independent of the last: irregularly irregular.
            let gap = pause * min(max(m * exp(0.23 * gauss() - 0.02), max(0.26, 0.58 * m)), 1.75 * m)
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
    private func has(_ s: ECGPattern.Sign) -> Bool { pattern.signs.contains(s) }
    /// Left bundle shape: the block itself, or a beat paced from the right ventricle.
    private var leftBundle: Bool { has(.lbbb) || pattern.rhythm == .paced }
    // Worked out once for each pattern, not for every point drawn.
    /// QRS width against a normal 90 ms.
    private var wide = 1.0
    private var qrs: [Wave] = []
    /// The biggest wave of the QRS, and the lead's usual T wave.
    private var mainWave = 0.0, usualT = 0.0

    private func shapeBeats() {
        wide = max(1, (pattern.qrsMs ?? (pattern.rhythm == .vt || pattern.rhythm == .paced ? 150 : leftBundle || has(.rbbb) ? 142 : 90)) / 90)
        qrs = waves
        usualT = tSize
        mainWave = qrs.max { abs($0.mV) < abs($1.mV) }?.mV ?? 0
        guard has(.qWaves) else { return }
        // A pathological Q: the lead first sees the force moving away, and loses R wave.
        if !isLimb && chest < 3 { qrs = qrs.map { $0.mV > 0 ? Wave(mV: 0, at: $0.at, half: $0.half) : $0 } }
        else {
            let tallest = qrs.map(\.mV).max() ?? 0
            qrs = qrs.map { $0.mV > 0 ? Wave(mV: $0.mV * 0.6, at: $0.at + 0.008, half: $0.half) : $0 }
            qrs.append(Wave(mV: -max(0.35, tallest * 0.4), at: -0.020 * wide, half: 0.0115))
        }
    }

    /// Start of the QRS to the R peak.
    private var qrsOnset: Double { has(.deltaWave) ? 0.075 : 0.040 * wide }
    /// Middle of the P wave to the R peak; the PR interval shortens as the heart speeds up.
    private var pOffset: Double {
        let pr = pattern.prMs.map { $0 / 1000 } ?? (has(.deltaWave) ? 0.10 : min(max(0.16 - (hr - 70) * 0.0005, 0.11), 0.17))
        return pr - pHalf + qrsOnset
    }

    /// The monitor's lead in millivolts.
    func ecg(at t: Double) -> Double {
        let drift = 0.015 * (resp(at: t) - 0.5)
        if pattern.rhythm == .vf {
            // No complexes at all: coarse, chaotic waves.
            return drift + 0.34 * (0.7 + 0.3 * sin(0.9 * t)) * (sin(2 * .pi * 4.3 * t + 1.7 * sin(1.3 * t)) + 0.5 * sin(2 * .pi * 6.9 * t + 1.2 * sin(2.1 * t)))
        }
        let size = has(.lowVoltage) ? (isLimb ? 0.36 : 0.5) : 1.0
        var v = drift + atrial(t) * size + (has(.prDepression) ? prSegment(t) : 0)
        // ST shifts are measured in mm on the paper, so low voltage doesn't shrink them.
        for b in beats where t - b.r < 0.9 && b.r - t < 0.16 { v += complex(t - b.r, b) * size + st(t - b.r, b) }
        return v
    }

    // MARK: Leads

    private var isLimb: Bool { !pattern.lead.hasPrefix("V") }
    private var chest: Int { (Int(pattern.lead.dropFirst()) ?? 1) - 1 }

    /// What a limb lead sees of a force of `mV` pointing at `degrees` in the frontal plane.
    /// All six come from I and aVF, so they agree with each other as real ones do.
    private func limb(_ mV: Double, _ degrees: Double) -> Double {
        let i = mV * cos(degrees * .pi / 180), f = mV * sin(degrees * .pi / 180)
        switch pattern.lead {
        case "I": return i
        case "aVF": return f
        case "III": return f - i / 2
        case "aVR": return -(f + i / 2 + i) / 2
        case "aVL": return i - (f + i / 2) / 2
        default: return f + i / 2                   // II
        }
    }

    // MARK: Atria

    private func atrial(_ t: Double) -> Double {
        switch pattern.rhythm {
        case .afib:
            // Fine, ever-changing fibrillation of the baseline instead of P waves.
            let k = isLimb ? (["II", "III", "aVF"].contains(pattern.lead) ? 0.8 : 0.4) : [1.25, 0.9, 0.6, 0.45, 0.4, 0.4][chest]
            let swell = 0.75 + 0.25 * sin(t * 2.1)
            return k * swell * (0.055 * sin(2 * .pi * 6.1 * t + 1.4 * sin(t * 2.3)) + 0.032 * sin(2 * .pi * 8.7 * t + 1.1 * sin(t * 3.7)))
        case .flutter:
            // Saw-tooth at about 300 a minute, locked to the conducted beats.
            guard let b = beats.last(where: { $0.r <= t }) ?? beats.first else { return 0 }
            let next = beats.first(where: { $0.r > t })?.r ?? b.r + b.mean
            let teeth = max(1, (300 / 60 * b.mean).rounded())
            let phase = (t - b.r) / max(0.1, next - b.r) * teeth * 2 * .pi
            let saw = -0.15 * (sin(phase) + 0.42 * sin(2 * phase) + 0.18 * sin(3 * phase))
            return isLimb ? limb(saw, 85) : saw * [-0.7, -0.35, 0.1, 0.25, 0.35, 0.4][chest]
        default:
            let size = has(.flatP) ? 0.12 : has(.tallP) ? 2.2 : 1.0
            var v = 0.0
            for p in pWaves where abs(t - p) < 0.13 {
                if isLimb { v += limb(0.13, 55) * bump(t - p, 0.021, 0.024) }
                else if chest == 0 { v += 0.06 * bump(t - p + 0.014, 0.013, 0.013) - 0.045 * bump(t - p - 0.020, 0.014, 0.014) }
                else { v += 0.075 * bump(t - p, 0.021, 0.024) }
            }
            return v * size
        }
    }

    /// PR depression, seen in pericarditis (and the opposite in aVR).
    private func prSegment(_ t: Double) -> Double {
        guard let b = beats.first(where: { $0.r > t }), b.r - t < 0.3 else { return 0 }
        return (pattern.lead == "aVR" ? 0.09 : -0.08) * ramp(t, b.r - b.pOffset + 0.03, b.r - b.pOffset + 0.06) * (1 - ramp(t, b.r - 0.030, b.r - 0.014))
    }

    // MARK: Ventricles

    /// One bump of a complex: size in mV, time from the R peak, half width.
    private struct Wave { var mV: Double; var at: Double; var half: Double }

    /// QRS and T wave, `x` seconds from the R peak.
    private func complex(_ x: Double, _ b: Beat) -> Double {
        if b.ectopic {
            let up = pattern.lead == "aVR" ? -1.0 : 1.0
            return up * (1.2 * bump(x, 0.034, 0.038) - 0.42 * bump(x - 0.23, 0.060, 0.050))
        }
        if pattern.rhythm == .torsades {
            // Broad complexes whose direction twists around the baseline.
            return 1.5 * sin(2 * .pi * (b.r + x) / 4.6) * (bump(x, 0.050, 0.055) - 0.6 * bump(x - 0.5 * b.mean, 0.050, 0.050))
        }
        var v = 0.0
        for w in qrs { v += b.height * w.mV * bump(x - w.at, w.half, w.half) }
        if has(.deltaWave) { v += 0.32 * mainWave * ramp(x, -0.075, -0.018) * (1 - ramp(x, -0.018, 0.004)) }
        if has(.osbornWave) { v += (mainWave < 0 ? -0.32 : 0.32) * bump(x - 0.046 * wide, 0.011, 0.014) }
        if pattern.rhythm == .paced { v += 0.75 * bump(x + 0.082, 0.004, 0.004) }

        let pace = self.pace(b), peak = tPeak(b)
        if has(.uWave) { v += 0.14 * bump(x - peak - 0.17 * pace, 0.036 * pace, 0.040 * pace) }
        var size = usualT, left = 0.050 * pace, right = 0.032 * pace
        switch pattern.tWave {
        case .upright:  size = max(abs(size), 0.22)
        case .inverted: size = -max(abs(size), 0.30)
        case .flat:     size = 0.02
        case .peaked:   size = isLimb ? max(0.62, abs(size) * 2) : max(0.95, abs(size) * 2.4); left = 0.032 * pace; right = 0.028 * pace
        case .biphasic:
            v += 0.20 * bump(x - peak + 0.035 * pace, 0.028 * pace, 0.022 * pace)
            return v - 0.20 * bump(x - peak - 0.025 * pace, 0.020 * pace, 0.028 * pace)
        case nil: break
        }
        return v + size * bump(x - peak, left, right)
    }

    /// The QRS this lead sees: normal, or with a bundle branch block, hypertrophy or VT.
    private var waves: [Wave] {
        let w = wide, axis = has(.rvh) ? 115.0 : has(.lvh) ? 5 : leftBundle ? 15 : pattern.rhythm == .vt ? 75 : 52
        if pattern.rhythm == .vt {
            // Broad complexes running straight into an opposite T wave.
            let mV = isLimb ? limb(1.0, axis) : [0.95, 1.1, 0.8, -0.5, -0.9, -1.0][chest]
            return [Wave(mV: mV, at: 0, half: 0.034 * w / 1.6), Wave(mV: mV * 0.55, at: 0.050, half: 0.024 * w / 1.6)]
        }
        if isLimb {
            let size = has(.lvh) ? 1.45 : 0.98
            func force(_ mV: Double, _ degrees: Double, _ at: Double, _ half: Double) -> Wave { Wave(mV: limb(mV, degrees), at: at, half: half) }
            if leftBundle { return [force(size * 0.85, axis, -0.012, 0.020), force(size * 0.80, axis - 5, 0.036, 0.020)] }
            if has(.rbbb) { return [force(0.10, axis + 150, -0.024, 0.006), force(size, axis, 0, 0.0095), force(0.34, 175, 0.050, 0.019)] }
            if w > 1.25 { return [force(size * 0.8, axis, -0.012, 0.016 * w / 1.3), force(size * 0.6, axis, 0.036, 0.016 * w / 1.3)] }
            return [force(0.10, axis + 150, -0.024, 0.0065), force(size, axis, 0, 0.0092), force(0.20, axis + 170, 0.024, 0.0085)]
        }
        let i = chest
        if leftBundle {
            let r = [0.10, 0.15, 0.20, 0.45, 0.80, 0.85][i], s = [-1.35, -1.75, -1.50, -0.70, 0, 0][i], late = [0, 0, 0, 0.25, 0.75, 0.78][i]
            return [Wave(mV: r, at: i < 4 ? -0.030 : -0.012, half: i < 4 ? 0.008 : 0.020), Wave(mV: s, at: 0.014, half: 0.027), Wave(mV: late, at: 0.036, half: 0.020)]
        }
        if has(.rbbb) {
            let r = [0.25, 0.40, 0.70, 1.15, 1.20, 0.95][i], s = [-0.40, -0.85, -0.75, -0.40, -0.10, 0][i], late = [0.95, 0.60, 0.15, -0.20, -0.32, -0.34][i]
            return [Wave(mV: r, at: -0.020 + 0.004 * Double(i), half: 0.009), Wave(mV: s, at: 0.010, half: 0.009), Wave(mV: late, at: 0.050, half: 0.018)]
        }
        var q = [0, 0, 0, -0.04, -0.08, -0.09][i]
        var r = [0.22, 0.40, 0.75, 1.30, 1.35, 1.05][i], s = [-0.95, -1.35, -0.90, -0.48, -0.20, -0.07][i]
        if has(.lvh) { r = [0.15, 0.25, 0.60, 1.50, 2.20, 1.90][i]; s = [-1.60, -2.10, -1.30, -0.50, -0.15, 0][i] }
        if has(.rvh) { q = 0; r = [0.95, 0.90, 0.85, 0.85, 0.70, 0.55][i]; s = [-0.15, -0.55, -0.80, -0.90, -0.75, -0.60][i] }
        let rAt = [-0.014, -0.012, -0.008, -0.002, 0, 0][i], sAt = [0.010, 0.012, 0.016, 0.020, 0.022, 0.023][i]
        return [Wave(mV: q, at: -0.022 * w, half: 0.006 * w), Wave(mV: r, at: rAt * w, half: 0.0092 * w), Wave(mV: s, at: sAt * w, half: 0.0095 * w)]
    }

    private var tSize: Double {
        if pattern.rhythm == .vt { return -0.45 * (waves.first?.mV ?? 0) }
        if isLimb { return leftBundle ? limb(0.28, 195) : limb(pattern.rhythm == .afib || pattern.rhythm == .flutter ? 0.18 : 0.26, 45) }
        if leftBundle { return [0.42, 0.55, 0.50, 0.25, -0.25, -0.28][chest] }
        if has(.rbbb) { return [-0.28, -0.18, 0.15, 0.32, 0.30, 0.25][chest] }
        if has(.rvh) { return [-0.22, -0.20, -0.10, 0.15, 0.22, 0.20][chest] }
        return [0.03, 0.36, 0.42, 0.40, 0.33, 0.26][chest]
    }

    private func st(_ x: Double, _ b: Beat) -> Double {
        var mm = pattern.stMm
        if mm == 0, leftBundle, !isLimb { mm = [1.2, 1.8, 1.5, 0, -0.8, -0.8][chest] }
        guard mm != 0, !b.ectopic, pattern.rhythm != .torsades else { return 0 }
        let pace = self.pace(b), peak = tPeak(b), j = 0.034 * wide
        let on = ramp(x, j - 0.012, j + 0.012)
        // Elevation melts into the T wave; depression returns to the line before it.
        let off = mm > 0 ? ramp(x, peak - 0.01, peak + 0.095 * pace) : ramp(x, peak - 0.06 * pace, peak + 0.01)
        let along = min(max((x - j) / max(0.02, peak - j), 0), 1)
        // Saddle-shaped in pericarditis; an infarct's elevation is domed.
        let dome = sin(.pi * along)
        let shape = pattern.concaveSt ? 0.62 + 0.38 * along * along : mm > 0 ? 1 + 0.4 * dome * dome : 1
        return mm * 0.1 * shape * on * (1 - off)
    }

    private func pace(_ b: Beat) -> Double { min(max((0.5 * (b.rr + b.mean)).squareRoot(), 0.58), 1.2) }
    /// QT runs from the start of the QRS to the end of the T wave.
    private func tPeak(_ b: Beat) -> Double {
        max(0.034 * wide + 0.07, (pattern.qtcMs ?? 405) / 1000 * pace(b) + max(0, wide - 1) * 0.045 - 0.040 * wide - 0.080 * pace(b))
    }

    // MARK: Pulse and breathing

    /// Finger pulse, 0…about 1.1. Each wave arrives just after its heartbeat, and a
    /// beat that came early (AF) pushes out a smaller one.
    func pleth(at t: Double) -> Double {
        if pattern.rhythm == .vf { return 0 }           // no output, no pulse
        let output = pattern.rhythm == .torsades ? 0.3 : 1.0
        var v = 0.0
        for b in beats {
            let x = t - b.r - 0.17
            guard x > -0.1, x < 1.4 else { continue }
            let k = min(max(b.mean.squareRoot(), 0.62), 1.1)
            let fill = min(max(1 - 1.1 * (1 - b.rr / b.mean), 0.35), 1.2)
            v += output * fill * (0.92 * bump(x - 0.13 * k, 0.050 * k, 0.105 * k) + 0.36 * bump(x - 0.38 * k, 0.060 * k, 0.110 * k))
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
