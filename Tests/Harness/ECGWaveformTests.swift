import Foundation

func runECGWaveformTests() {
    /// `seconds` of signal ending at t = 1000.
    func signal(_ p: ECGPattern, hr: Double, seconds: Double = 60) -> MonitorSignal {
        let s = MonitorSignal(seed: 42)
        s.advance(to: 1000, history: seconds, pattern: p, hr: hr, rr: 16)
        return s
    }
    func gaps(_ s: MonitorSignal) -> [Double] { s.beats.dropFirst().map(\.rr) }
    func mean(_ a: [Double]) -> Double { a.reduce(0, +) / Double(max(1, a.count)) }
    func spread(_ a: [Double]) -> Double { let m = mean(a); return (mean(a.map { ($0 - m) * ($0 - m) })).squareRoot() / m }
    /// Average level around an offset from the R peak, over every whole beat.
    func level(_ s: MonitorSignal, _ offset: Double) -> Double {
        mean(s.beats.dropFirst(3).dropLast(3).map { s.ecg(at: $0.r + offset) })
    }

    suite("ECG: reading what the server sends") {
        check(ECGPattern(nil) == ECGPattern(), "nothing sent = normal sinus")
        check(ECGPattern(["rhythm": "something new"]).rhythm == .sinus, "unknown rhythm = sinus")
        let p = ECGPattern(["lead": "V3", "rhythm": "sinus", "pr_ms": 230, "st_mm": -1.5, "t_wave": "flat", "signs": ["low_voltage", "new"]])
        check(p.prMs == 230 && p.stMm == -1.5 && p.tWave == .flat && p.signs == [.lowVoltage] && p.lead == "V3", "every detail read")
        check(ECGPattern(p.dict) == p && ECGPattern(ECGPattern().dict) == ECGPattern(), "saved and read back the same")
        check(ECGPattern(["lead": "V9"]).lead == "II", "unknown lead = II")
        check(ECGPattern(["rhythm": "complete_block"]).rhythm == .completeBlock, "complete block")
        check(ECGPattern(["st_mm": 99]).stMm == 6, "impossible values are limited")
    }

    suite("ECG: rate matches the monitor") {
        for r in ECGPattern.Rhythm.allCases {
            for hr in [45.0, 78, 154] {
                let s = signal(ECGPattern(rhythm: r), hr: hr, seconds: 120)
                let shown = 60 / mean(gaps(s))
                check(abs(shown - hr) / hr < 0.06, "\(r) at \(Int(hr)) draws \(Int(shown.rounded())) beats a minute")
            }
        }
    }

    suite("ECG: normal rhythm") {
        let s = signal(ECGPattern(), hr: 72)
        check(spread(gaps(s)) < 0.03 && spread(gaps(s)) > 0.002, "regular, but not robotic")
        check(s.pWaves.count >= s.beats.count - 1, "a P wave for every beat")
        check(abs(level(s, 0) - 1.08) < 0.08, "R wave about 1 mV (10 small squares)")
        check(level(s, -0.145) > 0.08, "P wave before the QRS")
        check(abs(level(s, 0.10)) < 0.06, "ST segment on the baseline")
        check((0.18...0.32).contains((20...40).map { level(s, Double($0) / 100) }.max() ?? 0), "upright T wave")
    }

    suite("ECG: atrial fibrillation") {
        let s = signal(ECGPattern(rhythm: .afib), hr: 154)
        check(s.pWaves.isEmpty, "no P waves")
        check(spread(gaps(s)) > 0.12, "irregularly irregular")
        check(gaps(s).min()! > 0.25, "never faster than a heart can conduct")
        let quiet = (0..<200).map { s.ecg(at: s.beats[20].r + 0.0005 * Double($0) - 0.15) }
        check((quiet.max()! - quiet.min()!) > 0.02, "the baseline fibrillates")
    }

    suite("ECG: other patterns") {
        let base = signal(ECGPattern(), hr: 96)
        var p = ECGPattern(); p.stMm = -1.5
        check(abs(level(signal(p, hr: 96), 0.08) - level(base, 0.08) + 0.15) < 0.04, "ST depression is 1.5 mm")
        p = ECGPattern(); p.stMm = 2
        check(abs(level(signal(p, hr: 96), 0.055) - level(base, 0.055) - 0.2) < 0.04, "ST elevation is 2 mm")
        p = ECGPattern(); p.signs = [.lowVoltage]
        check(level(signal(p, hr: 54), 0) < 0.5, "low voltage: QRS under 5 mm")
        p = ECGPattern(); p.prMs = 230
        let long = signal(p, hr: 108)
        check(abs((long.beats[10].r - long.pWaves[10]) - (0.230 - 0.045 + 0.040)) < 0.001, "PR interval 230 ms")
        p = ECGPattern(); p.tWave = .peaked
        check((20...40).map { level(signal(p, hr: 72), Double($0) / 100) }.max()! > 0.6, "peaked T wave")
        let chb = signal(ECGPattern(rhythm: .completeBlock), hr: 40)
        check(Double(chb.pWaves.count) > 1.6 * Double(chb.beats.count), "complete block: more P waves than beats")
        let w = signal(ECGPattern(rhythm: .mobitz1), hr: 60)
        check(abs(Double(w.pWaves.count) / Double(w.beats.count) - 4.0 / 3) < 0.08, "Wenckebach drops one beat in four")
    }

    suite("ECG: every lead") {
        func strip(_ lead: String, _ p: ECGPattern = ECGPattern()) -> MonitorSignal { var q = p; q.lead = lead; return signal(q, hr: 75, seconds: 20) }
        func qrs(_ s: MonitorSignal) -> (min: Double, max: Double) { let v = (-40...60).map { level(s, Double($0) / 1000) }; return (v.min()!, v.max()!) }
        let normal = Dictionary(uniqueKeysWithValues: ECGPattern.leads.map { ($0, strip($0)) })
        // Einthoven and Goldberger hold at every moment.
        let times = (0..<800).map { 999 - Double($0) * 0.01 }
        func worst(_ p: ECGPattern) -> Double {
            let s = Dictionary(uniqueKeysWithValues: ECGPattern.leads.prefix(6).map { ($0, strip($0, p)) })
            return times.map { t in let v = { (l: String) in s[l]!.ecg(at: t) - 0.015 * (s[l]!.resp(at: t) - 0.5) }
                return max(abs(v("I") + v("III") - v("II")), abs(v("aVR") + v("aVL") + v("aVF"))) }.max()!
        }
        for sign in [ECGPattern.Sign.lbbb, .rbbb, .lvh, .rvh] { var p = ECGPattern(); p.signs = [sign]; check(worst(p) < 1e-9, "\(sign): limb leads agree") }
        check(worst(ECGPattern()) < 1e-9, "normal: limb leads agree with each other")
        let v1 = qrs(normal["V1"]!), v5 = qrs(normal["V5"]!), avr = qrs(normal["aVR"]!)
        check(-v1.min > v1.max && v5.max > -v5.min && -avr.min > avr.max, "S in V1, R in V5, aVR upside down")

        // Each finding, where a student looks for it.
        func with(_ change: (inout ECGPattern) -> Void) -> ECGPattern { var p = ECGPattern(); change(&p); return p }
        func tWave(_ s: MonitorSignal) -> (min: Double, max: Double) { let v = (18...42).map { level(s, Double($0) / 100) }; return (v.min()!, v.max()!) }
        for lead in ECGPattern.leads {
            let up = level(strip(lead, with { $0.stMm = 4 }), 0.055) - level(normal[lead]!, 0.055)
            check(abs(up - 0.4) < 0.06, "4 mm ST elevation in \(lead) (\(up))")
            check(tWave(strip(lead, with { $0.tWave = .inverted })).min < -0.2, "inverted T in \(lead)")
            check(tWave(strip(lead, with { $0.tWave = .peaked })).max > 0.55, "peaked T in \(lead)")
            check(qrs(strip(lead, with { $0.signs = [.qWaves] })).min < -0.25, "Q wave in \(lead)")
        }
        let r = qrs(strip("V1", with { $0.signs = [.rbbb] })), l = qrs(strip("V6", with { $0.signs = [.lbbb] }))
        check(r.max > 0.7 && l.max > 0.7 && l.min > -0.1, "bundle branch blocks")
        check(-qrs(strip("V1", with { $0.signs = [.lvh] })).min + qrs(strip("V5", with { $0.signs = [.lvh] })).max >= 3.5, "LVH meets the voltage criterion")
        check(qrs(strip("V1", with { $0.signs = [.rvh] })).max > 0.7, "RVH: tall R in V1")
        check(strip("II", with { $0.signs = [.uWave] }).beats.count > 5 && level(strip("II", with { $0.signs = [.uWave] }), 0.40) > level(normal["II"]!, 0.40) + 0.06, "U wave after the T")
        check(level(strip("II", with { $0.signs = [.deltaWave] }), -0.045) > level(normal["II"]!, -0.045) + 0.1, "delta wave")
        let ectopic = strip("II", with { $0.signs = [.ectopicBeats] })
        check(ectopic.beats.contains(where: \.ectopic) && ectopic.beats.filter { !$0.ectopic }.count > 2 * ectopic.beats.filter(\.ectopic).count, "occasional ectopic beats")

        // Everything fits on the paper that is drawn for it.
        for lead in ECGPattern.leads {
            for p in [with { _ in }, with { $0.stMm = 6 }, with { $0.stMm = -5 }, with { $0.signs = [.lvh]; $0.stMm = 3 }, with { $0.signs = [.lbbb] },
                      ECGPattern(rhythm: .vt), ECGPattern(rhythm: .torsades), ECGPattern(rhythm: .vf), ECGPattern(rhythm: .paced)] {
                var q = p; q.lead = lead
                let f = q.frame, s = strip(lead, p), v = times.map { s.ecg(at: $0) }
                check(v.max()! < f.top + 0.05 && -v.min()! < f.bottom + 0.05 && (f.top + f.bottom) * f.gain <= 30, "\(lead) \(p.dict) fits (\(f))")
            }
        }
        check(ECGPattern().frame == .init(top: 1.35, bottom: 0.45, gain: 10), "a normal lead II keeps its usual paper")
    }

    suite("ECG: what is drawn never changes") {
        let s = MonitorSignal(seed: 7)
        var p = ECGPattern(); p.stMm = 1
        s.advance(to: 1000, history: 12, pattern: p, hr: 80, rr: 16)
        let times = (0..<400).map { 999.9 - Double($0) * 0.02 }
        let before = times.map { s.ecg(at: $0) }, pulse = times.map { s.pleth(at: $0) }
        for i in 1...60 { s.advance(to: 1000 + Double(i) / 30, history: 12, pattern: p, hr: 120, rr: 24) }
        let moved = zip(times, before).map { abs(s.ecg(at: $0) - $1) }.max()!
        check(moved < 1e-9, "past ECG stays put when the heart rate changes (\(moved))")
        check(zip(times, pulse).map { abs(s.pleth(at: $0) - $1) }.max()! < 1e-9, "past pulse keeps its place")
        s.advance(to: 1008, history: 12, pattern: p, hr: 120, rr: 24)
        check(abs(60 / mean(s.beats.filter { $0.r > 1003 }.map(\.rr)) - 120) < 5, "new beats take the new rate")
        s.advance(to: 5000, history: 12, pattern: p, hr: 120, rr: 24)
        check(s.beats.count < 45 && s.beats.first!.r < 4990, "coming back later starts afresh")
        check(times.indices.allSatisfy { let v = s.pleth(at: 5000 - Double($0) * 0.02); return v > -0.01 && v < 1.6 }, "pulse stays on its lane")
    }
}
