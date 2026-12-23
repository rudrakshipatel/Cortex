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
        let p = ECGPattern(["rhythm": "sinus", "prMs": 230, "stMm": -1.5, "tWave": "flat", "lowVoltage": true])
        check(p.prMs == 230 && p.stMm == -1.5 && p.tWave == .flat && p.lowVoltage, "every detail read")
        check(ECGPattern(["rhythm": "complete_block"]).rhythm == .completeBlock, "complete block")
        check(ECGPattern(["stMm": 99]).stMm == 4, "impossible values are limited")
    }

    suite("ECG: rate matches the monitor") {
        for r in [ECGPattern.Rhythm.sinus, .afib, .flutter, .svt, .vt, .mobitz1, .mobitz2, .completeBlock] {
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
        check(abs(level(signal(p, hr: 96), 0.10) - level(base, 0.10) - 0.2) < 0.04, "ST elevation is 2 mm")
        p = ECGPattern(); p.lowVoltage = true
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
