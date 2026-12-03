import SwiftUI
import QuartzCore

// =============================================================================
// Simulator — unified real-time audio waveform.
//
// ONE controller drives the waveform under the patient character for BOTH audio
// sources: the microphone (while the doctor speaks) and the TTS playback (while
// the AI patient speaks). Each source pushes a normalized 0…1 level via
// `ingest(_:)`; the controller does NOT care which source it came from, so
// switching doctor ↔ patient is seamless (no restart, no flicker).
//
// The level is shaped by a fast attack (~110 ms) and a slow exponential release
// (~720 ms) envelope, with a short peak-hold between audio callbacks and a subtle
// idle "breathing" baseline so the line is never fully flat/dead. Bars are built
// symmetrically with an organic per-bar shimmer. Driven by a CADisplayLink so it
// stays smooth; `ingest` is thread-safe (called from the audio thread).
// =============================================================================

/// Map a dBFS reading (≈ −160…0) to a perceptual 0…1 level, gated below −50 dB so
/// room noise reads as silence.
func simAudioLevel(fromDB db: Double) -> Double {
    let minDb = -50.0, maxDb = -10.0
    guard db.isFinite, db > minDb else { return 0 }
    let n = min(1, max(0, (db - minDb) / (maxDb - minDb)))
    return pow(n, 0.6)   // perceptual curve
}

/// Map a linear RMS amplitude (0…1) to the same perceptual level.
func simAudioLevel(fromRMS rms: Double) -> Double {
    guard rms > 1e-7 else { return 0 }
    return simAudioLevel(fromDB: 20 * log10(rms))
}

final class SimWaveformEngine: ObservableObject, @unchecked Sendable {
    static let barCount = 15
    @Published private(set) var bars: [CGFloat] = Array(repeating: 0.08, count: SimWaveformEngine.barCount)

    // Envelope tuning.
    private let attack = 0.11        // ~110 ms rise (smooth activation)
    private let release = 0.72       // ~720 ms fall (natural decay, 650–800 ms band)
    private let rawDecay = 0.13      // peak-hold decay between audio callbacks
    private let idleLevel = 0.07     // subtle idle breathing floor

    // State (lock-guarded field is written from the audio thread; the rest is only
    // touched inside `tick`, which runs on the main run loop via CADisplayLink).
    private let lock = NSLock()
    private var pendingRaw = 0.0
    private var rawLevel = 0.0
    private var level = 0.0
    private var phase = 0.0
    private var link: CADisplayLink?
    private var proxy: SimWaveformProxy?
    private var lastTs: CFTimeInterval = 0

    /// Push an instantaneous normalized level (0…1). Thread-safe — called from the
    /// mic tap thread and from the playback meter timer. Peak-held until the next frame.
    func ingest(_ v: Double) {
        let c = min(1, max(0, v))
        lock.lock(); if c > pendingRaw { pendingRaw = c }; lock.unlock()
    }

    /// Begin animating (idle until audio arrives). Safe to call repeatedly.
    func start() {
        guard link == nil else { return }
        lastTs = 0
        let p = SimWaveformProxy(self); proxy = p
        let l = CADisplayLink(target: p, selector: #selector(SimWaveformProxy.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    /// Stop animating and settle back to idle.
    func stop() {
        link?.invalidate(); link = nil; proxy = nil
        lock.lock(); pendingRaw = 0; lock.unlock()
        level = 0; rawLevel = 0; phase = 0
        bars = Array(repeating: 0.08, count: Self.barCount)
    }

    fileprivate func tick(_ l: CADisplayLink) {
        let now = l.timestamp
        let dt = lastTs == 0 ? 1.0 / 60 : min(0.05, now - lastTs)
        lastTs = now
        phase += dt

        lock.lock(); let incoming = pendingRaw; pendingRaw = 0; lock.unlock()
        // Peak-hold the raw level with a fast decay so it tracks the audio envelope
        // between callbacks (which arrive less often than display frames).
        rawLevel = max(incoming, rawLevel * exp(-dt / rawDecay))
        let inst = rawLevel

        // Fast attack when rising, slow exponential release when falling.
        let tau = inst > level ? attack : release
        level += (inst - level) * (1 - exp(-dt / tau))

        // Subtle idle breathing so the waveform keeps gentle life even in silence.
        let idle = idleLevel * (0.55 + 0.45 * sin(phase * 1.7))
        let shown = max(idle, level)

        let mid = Double(Self.barCount - 1) / 2
        var out = [CGFloat](repeating: 0, count: Self.barCount)
        for i in 0..<Self.barCount {
            let d = abs(Double(i) - mid) / mid            // 0 centre … 1 edge
            let shape = 1 - 0.7 * (d * d)                 // rounded, taller centre
            // Organic shimmer from two detuned sines — symmetric about the centre.
            let w1 = 0.5 + 0.5 * sin(phase * 6.5 + Double(i) * 0.8)
            let w2 = 0.5 + 0.5 * sin(phase * 3.1 - Double(i) * 0.5)
            let wobble = 0.45 + 0.4 * w1 + 0.15 * w2
            let h = shown * shape * wobble
            out[i] = CGFloat(min(1, max(0.04, h)))
        }
        bars = out
    }
}

/// Weak CADisplayLink target so the link doesn't retain the engine (no cycle).
private final class SimWaveformProxy {
    weak var target: SimWaveformEngine?
    init(_ t: SimWaveformEngine) { target = t }
    @objc func tick(_ l: CADisplayLink) { target?.tick(l) }
}

// MARK: - View

/// Minimal, symmetrical, premium waveform. Reads the live bar heights from the
/// shared `SimWaveformEngine`.
struct SimWaveformView: View {
    @ObservedObject var engine: SimWaveformEngine
    var tint: Color = Sim.accent
    var maxHeight: CGFloat = 30
    var barWidth: CGFloat = 4

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            ForEach(engine.bars.indices, id: \.self) { i in
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(colors: [tint.opacity(0.55), tint],
                                       startPoint: .bottom, endPoint: .top)
                    )
                    .frame(width: barWidth, height: max(barWidth, engine.bars[i] * maxHeight))
            }
        }
        .frame(height: maxHeight)
        .drawingGroup()   // render the whole waveform on the GPU — smooth at 60fps
        .accessibilityHidden(true)
    }
}
