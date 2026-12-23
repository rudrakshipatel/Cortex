import Foundation

// =============================================================================
// A 12-lead ECG as numbers: millivolts in each lead at each moment.
//
// Drawn from measurements (server `sim-case-image`), because an image model can't
// draw a correct ECG. The limb leads all come from I and aVF, so they agree with
// each other exactly as real ones do (II = I + III). Beat times come from
// MonitorSignal, the same rhythms as the live monitor.
// Foundation only, so it runs in Tests/run_harness.sh.
// =============================================================================

struct ECG12Spec {
    enum Bundle: String { case none, rbbb, lbbb }
    enum TShape: String { case upright, inverted, flat, peaked, biphasic }
    struct Lead { var stMm = 0.0; var concave = false; var t: TShape?; var q = false }

    static let leadNames = ["I", "II", "III", "aVR", "aVL", "aVF", "V1", "V2", "V3", "V4", "V5", "V6"]

    var rhythm: ECGPattern.Rhythm = .sinus
    var rate = 72.0
    var prMs: Double?, qrsMs: Double?, qtcMs: Double?, axisDeg: Double?
    var bundle: Bundle = .none
    var lvh = false, rvh = false, lowVoltage = false, prDepression = false
    /// Only the leads that differ from normal.
    var leads: [String: Lead] = [:]
    /// Described findings the drawing can't show.
    var notDrawn: [String] = []

    init() {}

    init?(_ d: [String: Any]?) {
        guard let d, let r = (d["rhythm"] as? String).flatMap(ECGPattern.Rhythm.init(rawValue:)),
              let hr = (d["rate"] as? NSNumber)?.doubleValue, hr.isFinite, hr > 0 else { return nil }
        func num(_ k: String) -> Double? { (d[k] as? NSNumber)?.doubleValue }
        rhythm = r; rate = min(max(hr, 25), 230)
        prMs = num("pr_ms"); qrsMs = num("qrs_ms"); qtcMs = num("qtc_ms"); axisDeg = num("axis_deg")
        bundle = (d["bundle"] as? String).flatMap(Bundle.init(rawValue:)) ?? .none
        lvh = d["lvh"] as? Bool ?? false; rvh = d["rvh"] as? Bool ?? false
        lowVoltage = d["low_voltage"] as? Bool ?? false
        prDepression = d["pr_depression"] as? Bool ?? false
        for (name, v) in d["leads"] as? [String: [String: Any]] ?? [:] where Self.leadNames.contains(name) {
            leads[name] = Lead(stMm: (v["st_mm"] as? NSNumber)?.doubleValue ?? 0, concave: v["concave"] as? Bool ?? false,
                               t: (v["t"] as? String).flatMap(TShape.init(rawValue:)), q: v["q"] as? Bool ?? false)
        }
        notDrawn = d["not_drawn"] as? [String] ?? []
    }
}

struct ECG12Signal {
    /// One bump of a complex: size in mV, time from the R peak, width on each side.
    private struct Wave { var mV: Double; var at: Double; var left: Double; var right: Double }

    let spec: ECG12Spec
    private let beats: [MonitorSignal.Beat]
    private let pWaves: [Double]
    private let width: Double                       // QRS width against a normal 90 ms

    init(_ spec: ECG12Spec, seconds: Double = 10, seed: UInt64 = 7) {
        self.spec = spec
        var p = ECGPattern(rhythm: spec.rhythm)
        p.prMs = spec.prMs
        let qrs = spec.qrsMs ?? (spec.bundle == .none ? (spec.rhythm == .vt ? 150 : 90) : 142)
        p.qrsMs = qrs
        width = max(1, qrs / 90)
        let clock = MonitorSignal(seed: seed)
        clock.advance(to: seconds, history: seconds, pattern: p, hr: spec.rate, rr: 15)
        beats = clock.beats
        pWaves = clock.pWaves
    }

    /// R peaks inside the drawn time (for tests).
    func rPeaks(in range: ClosedRange<Double>) -> [Double] { beats.map(\.r).filter(range.contains) }

    func mV(_ lead: String, at t: Double) -> Double {
        let size = spec.lowVoltage ? (lead.hasPrefix("V") ? 0.5 : 0.36) : 1.0
        var v = atrial(lead, t) * size
        if spec.prDepression { v += prSegment(lead, t) }
        for b in beats where t - b.r < 0.8 && b.r - t < 0.2 { v += complex(lead, t - b.r, b) * size }
        // ST shifts are measured in mm on the paper, so low voltage doesn't shrink them.
        for b in beats where t - b.r < 0.8 && b.r - t < 0.05 { v += st(lead, t - b.r, b) }
        return v
    }

    // MARK: Leads

    /// Any limb lead from what lead I and aVF see (Einthoven and Goldberger).
    private func limb(_ lead: String, _ i: Double, _ f: Double) -> Double {
        switch lead {
        case "I": return i
        case "aVF": return f
        case "II": return f + i / 2
        case "III": return f - i / 2
        case "aVR": return -(f + i / 2 + i) / 2
        default: return i - (f + i / 2) / 2         // aVL
        }
    }
    /// The same, for a force of `mV` pointing at `degrees` in the frontal plane.
    private func limb(_ lead: String, _ mV: Double, degrees: Double) -> Double {
        limb(lead, mV * cos(degrees * .pi / 180), mV * sin(degrees * .pi / 180))
    }
    private func isLimb(_ lead: String) -> Bool { !lead.hasPrefix("V") }
    private func chest(_ lead: String) -> Int { (Int(lead.dropFirst()) ?? 1) - 1 }

    // MARK: Atria

    private func atrial(_ lead: String, _ t: Double) -> Double {
        switch spec.rhythm {
        case .afib:
            let k = isLimb(lead) ? (["II", "III", "aVF"].contains(lead) ? 0.8 : 0.4) : [1.25, 0.9, 0.6, 0.45, 0.4, 0.4][chest(lead)]
            let swell = 0.75 + 0.25 * sin(t * 2.1)
            return k * swell * (0.055 * sin(2 * .pi * 6.1 * t + 1.4 * sin(t * 2.3)) + 0.032 * sin(2 * .pi * 8.7 * t + 1.1 * sin(t * 3.7)))
        case .flutter:
            guard let b = beats.last(where: { $0.r <= t }) ?? beats.first else { return 0 }
            let next = beats.first(where: { $0.r > t })?.r ?? b.r + b.mean
            let teeth = max(1, (300 / 60 * b.mean).rounded())
            let phase = (t - b.r) / max(0.1, next - b.r) * teeth * 2 * .pi
            let saw = -0.15 * (sin(phase) + 0.42 * sin(2 * phase) + 0.18 * sin(3 * phase))
            // Negative saw-teeth below, small upright waves in V1.
            return isLimb(lead) ? limb(lead, saw, degrees: 85) : saw * [-0.7, -0.35, 0.1, 0.25, 0.35, 0.4][chest(lead)]
        default:
            var v = 0.0
            for p in pWaves where abs(t - p) < 0.13 {
                if isLimb(lead) { v += limb(lead, 0.13, degrees: 55) * bump(t - p, 0.021, 0.024) }
                else if lead == "V1" { v += 0.06 * bump(t - p + 0.014, 0.013, 0.013) - 0.045 * bump(t - p - 0.020, 0.014, 0.014) }
                else { v += 0.075 * bump(t - p, 0.021, 0.024) }
            }
            return v
        }
    }

    /// PR depression, seen in pericarditis (and the opposite in aVR).
    private func prSegment(_ lead: String, _ t: Double) -> Double {
        guard let b = beats.first(where: { $0.r > t }), b.r - t < 0.3 else { return 0 }
        return (lead == "aVR" ? 0.09 : -0.08) * ramp(t, b.r - b.pOffset + 0.03, b.r - b.pOffset + 0.06) * (1 - ramp(t, b.r - 0.030, b.r - 0.014))
    }

    // MARK: Ventricles

    private var axis: Double {
        spec.axisDeg ?? (spec.rvh ? 115 : spec.lvh ? 5 : spec.bundle == .lbbb ? 15 : spec.rhythm == .vt ? -80 : 52)
    }

    /// QRS and T wave, `x` seconds from the R peak.
    private func complex(_ lead: String, _ x: Double, _ b: MonitorSignal.Beat) -> Double {
        let change = spec.leads[lead] ?? ECG12Spec.Lead()
        var qrs = waves(lead)
        if change.q {
            // A pathological Q: the lead first sees the force moving away, and loses R wave.
            let tallest = qrs.map(\.mV).max() ?? 0
            if ["V1", "V2", "V3"].contains(lead) { qrs = qrs.map { $0.mV > 0 ? Wave(mV: 0, at: $0.at, left: $0.left, right: $0.right) : $0 } }
            else {
                qrs = qrs.map { $0.mV > 0 ? Wave(mV: $0.mV * 0.6, at: $0.at + 0.008, left: $0.left, right: $0.right) : $0 }
                qrs.append(Wave(mV: -max(0.35, tallest * 0.4), at: -0.020 * width, left: 0.012, right: 0.011))
            }
        }
        var v = 0.0
        for w in qrs { v += b.height * w.mV * bump(x - w.at, w.left, w.right) }

        // T wave
        let pace = self.pace(b), peak = tPeak(b)
        var size = tSize(lead), left = 0.050 * pace, right = 0.032 * pace
        switch change.t {
        case .upright:  size = max(abs(size), 0.22)
        case .inverted: size = -max(abs(size), 0.30)
        case .flat:     size = 0.02
        case .peaked:   size = isLimb(lead) ? max(0.55, abs(size) * 2) : max(0.95, abs(size) * 2.4); left = 0.032 * pace; right = 0.028 * pace
        case .biphasic:
            v += 0.20 * bump(x - peak + 0.035 * pace, 0.028 * pace, 0.022 * pace)
            size = -0.20; left = 0.020 * pace; right = 0.028 * pace
            return v + size * bump(x - peak - 0.025 * pace, left, right)
        case nil: break
        }
        return v + size * bump(x - peak, left, right)
    }

    /// The QRS a lead sees, normal or with bundle branch block, hypertrophy or VT.
    private func waves(_ lead: String) -> [Wave] {
        let w = width
        func wave(_ mV: Double, _ at: Double, _ half: Double) -> Wave { Wave(mV: mV, at: at, left: half, right: half) }
        if spec.rhythm == .vt {
            let mV = isLimb(lead) ? limb(lead, 1.15, degrees: axis) : [0.95, 1.1, 0.8, -0.5, -0.9, -1.0][chest(lead)]
            return [wave(mV, 0, 0.034 * w / 1.6), wave(mV * 0.55, 0.050, 0.024 * w / 1.6)]
        }
        if isLimb(lead) {
            let size = spec.lvh ? 1.45 : 1.05
            func force(_ mV: Double, _ degrees: Double, _ at: Double, _ half: Double) -> Wave { wave(limb(lead, mV, degrees: degrees), at, half) }
            switch spec.bundle {
            case .lbbb: return [force(size * 0.85, axis, -0.012, 0.020), force(size * 0.80, axis - 5, 0.036, 0.020)]
            case .rbbb: return [force(0.10, axis + 150, -0.024, 0.006), force(size, axis, 0, 0.0095), force(0.34, 175, 0.050, 0.019)]
            case .none: return w > 1.25
                ? [force(size * 0.8, axis, -0.012, 0.016 * w / 1.3), force(size * 0.6, axis, 0.036, 0.016 * w / 1.3)]
                : [force(0.10, axis + 150, -0.024, 0.0065), force(size, axis, 0, 0.0092), force(0.20, axis + 170, 0.024, 0.0085)]
            }
        }
        let i = chest(lead)
        switch spec.bundle {
        case .rbbb:
            let r = [0.25, 0.40, 0.70, 1.15, 1.20, 0.95][i], s = [-0.40, -0.85, -0.75, -0.40, -0.10, 0][i], late = [0.95, 0.60, 0.15, -0.20, -0.32, -0.34][i]
            return [wave(r, -0.020 + 0.004 * Double(i), 0.009), wave(s, 0.010, 0.009), wave(late, 0.050, 0.018)]
        case .lbbb:
            let r = [0.10, 0.15, 0.20, 0.45, 0.80, 0.85][i], s = [-1.35, -1.75, -1.50, -0.70, 0, 0][i], late = [0, 0, 0, 0.25, 0.75, 0.78][i]
            return [wave(r, i < 4 ? -0.030 : -0.012, i < 4 ? 0.008 : 0.020), wave(s, 0.014, 0.027), wave(late, 0.036, 0.020)]
        case .none:
            var q = [0, 0, 0, -0.04, -0.08, -0.09][i]
            var r = [0.22, 0.40, 0.75, 1.30, 1.35, 1.05][i], s = [-0.95, -1.35, -0.90, -0.48, -0.20, -0.07][i]
            if spec.lvh { r = [0.15, 0.25, 0.60, 1.50, 2.20, 1.90][i]; s = [-1.60, -2.10, -1.30, -0.50, -0.15, 0][i] }
            if spec.rvh { q = 0; r = [0.95, 0.90, 0.85, 0.85, 0.70, 0.55][i]; s = [-0.15, -0.55, -0.80, -0.90, -0.75, -0.60][i] }
            let rAt = [-0.014, -0.012, -0.008, -0.002, 0, 0][i], sAt = [0.010, 0.012, 0.016, 0.020, 0.022, 0.023][i]
            return [wave(q, -0.022 * w, 0.006 * w), wave(r, rAt * w, 0.0092 * w), wave(s, sAt * w, 0.0095 * w)]
        }
    }

    private func tSize(_ lead: String) -> Double {
        if spec.rhythm == .vt { return -0.45 * (waves(lead).first?.mV ?? 0) }
        let i = isLimb(lead) ? 0 : chest(lead)
        if spec.bundle == .lbbb { return isLimb(lead) ? limb(lead, 0.28, degrees: axis + 180) : [0.42, 0.55, 0.50, 0.25, -0.25, -0.28][i] }
        if isLimb(lead) { return limb(lead, spec.rhythm == .afib || spec.rhythm == .flutter ? 0.20 : 0.28, degrees: 45) }
        if spec.bundle == .rbbb { return [-0.28, -0.18, 0.15, 0.32, 0.30, 0.25][i] }
        if spec.rvh { return [-0.22, -0.20, -0.10, 0.15, 0.22, 0.20][i] }
        return [0.03, 0.36, 0.42, 0.40, 0.33, 0.26][i]
    }

    /// ST shift, in the lead's own millimetres.
    private func st(_ lead: String, _ x: Double, _ b: MonitorSignal.Beat) -> Double {
        let change = spec.leads[lead]
        var mm = change?.stMm ?? 0
        if mm == 0, spec.bundle == .lbbb, !isLimb(lead) { mm = [1.2, 1.8, 1.5, 0, -0.8, -0.8][chest(lead)] }
        guard mm != 0 else { return 0 }
        let pace = self.pace(b), peak = tPeak(b), j = 0.034 * width
        let on = ramp(x, j - 0.012, j + 0.012)
        // Elevation melts into the T wave; depression returns to the line before it.
        let off = mm > 0 ? ramp(x, peak - 0.01, peak + 0.095 * pace) : ramp(x, peak - 0.06 * pace, peak + 0.01)
        let along = min(max((x - j) / max(0.02, peak - j), 0), 1)
        let shape = change?.concave == true ? 0.62 + 0.38 * along * along : 1
        return mm * 0.1 * shape * on * (1 - off)
    }

    private func pace(_ b: MonitorSignal.Beat) -> Double { min(max(b.mean.squareRoot(), 0.58), 1.2) }
    private func tPeak(_ b: MonitorSignal.Beat) -> Double {
        // QT runs from the start of the QRS to the end of the T wave.
        max(0.034 * width + 0.07, (spec.qtcMs ?? 405) / 1000 * pace(b) + max(0, width - 1) * 0.045 - 0.040 * width - 0.080 * pace(b))
    }

    // MARK: Maths

    private func bump(_ x: Double, _ left: Double, _ right: Double) -> Double {
        let s = x / (x < 0 ? left : right)
        return abs(s) > 4.5 ? 0 : exp(-0.5 * s * s)
    }
    private func ramp(_ x: Double, _ a: Double, _ b: Double) -> Double {
        let u = min(max((x - a) / (b - a), 0), 1)
        return u * u * (3 - 2 * u)
    }
}
