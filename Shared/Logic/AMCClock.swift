import Foundation

// =============================================================================
// AMC exam mode — the station clock, kept to the millisecond.
//
// The clock counts down one part (reading time or a task). It's driven by a
// monotonic time source (seconds, e.g. CACurrentMediaTime), never by counting
// timer ticks, so it can stop and start at any instant and never drifts.
//
// It stops while the station is paused, while the paper blind is down, and for
// the AI's lag: from the moment the candidate finishes a question until the
// patient's (or examiner's) voice starts. `stop(at:)` accepts an instant in
// the recent past, so the lag can be cut from when the candidate actually
// stopped talking, even though the speech engine only confirms it later.
//
// Pure logic: no UI, no audio. Unit tests: Tests/Harness/AMCClockTests.swift.
// =============================================================================

struct AMCClock: Equatable {
    /// Length of this part, in seconds.
    private(set) var limit: Double
    /// Running time already banked (seconds).
    private(set) var banked: Double
    /// When the current running stretch began; nil while stopped. May be a
    /// moment in the near future (the patient's voice is about to be heard).
    private(set) var runningSince: Double?

    init(limit: Double, used: Double = 0) {
        self.limit = max(0, limit)
        self.banked = min(max(0, used), max(0, limit))
        self.runningSince = nil
    }

    var isRunning: Bool { runningSince != nil }

    /// Seconds used so far.
    func elapsed(at now: Double) -> Double {
        guard let s = runningSince else { return banked }
        return min(limit, banked + max(0, now - s))
    }

    /// Seconds left (never below 0).
    func remaining(at now: Double) -> Double { max(0, limit - elapsed(at: now)) }

    /// Whole seconds shown on the clock: 1:59.4 left shows 2:00 until it has
    /// really fallen below 1:59, and 0:00 only when time is fully up.
    func displaySeconds(at now: Double) -> Int {
        Int((remaining(at: now) - 1e-9).rounded(.up))
    }

    func isUp(at now: Double) -> Bool { remaining(at: now) <= 1e-6 }

    /// Start (or keep) running from `t`.
    mutating func start(at t: Double) {
        guard runningSince == nil else { return }
        runningSince = t
    }

    /// Stop at `t`. `t` may be in the past (the lag is cut from when the
    /// question really ended), but never before this stretch began, so time
    /// already counted in an earlier stretch is never handed back.
    mutating func stop(at t: Double) {
        guard let s = runningSince else { return }
        banked = min(limit, banked + max(0, t - s))
        runningSince = nil
    }

    /// The next moment the shown seconds change (or time runs out); nil while
    /// stopped or when time is up. Lets the app wake exactly then instead of
    /// polling.
    func nextChange(at now: Double) -> Double? {
        guard let s = runningSince else { return nil }
        let r = remaining(at: now)
        guard r > 1e-6 else { return nil }
        let shown = (r - 1e-9).rounded(.up)          // e.g. 120 while 119.0 < r ≤ 120
        let boundary = shown - 1                       // shown value changes when r reaches this
        let wait = r - boundary
        return max(now, s) + wait
    }
}

// MARK: - When did the candidate stop talking?

/// Tracks the last moment the mic heard the candidate's voice, against a
/// noise floor that follows the room, so the AI lag can be measured from the
/// real end of the question rather than from when the speech engine confirms it.
struct AMCSpeechEndTracker {
    private(set) var noiseFloor: Double = 0.3
    private(set) var lastVoiceAt: Double?
    /// The first voiced moment of the utterance in progress (since `startUtterance()`).
    private(set) var utteranceStartAt: Double?

    /// Feed one mic level (0…1, the waveform's perceptual scale) heard at `t`.
    mutating func feed(level: Double, at t: Double) {
        guard level.isFinite else { return }
        // The floor drops at once to a quieter room and creeps up slowly, so
        // speech never drags it up.
        if level < noiseFloor { noiseFloor = level } else { noiseFloor += (level - noiseFloor) * 0.01 }
        if level > 0.35 && level > noiseFloor + 0.2 {
            lastVoiceAt = t
            if utteranceStartAt == nil { utteranceStartAt = t }
        }
    }

    /// Begin listening for the next utterance (after a commit, a reply or a part switch).
    mutating func startUtterance() { utteranceStartAt = nil }

    /// When the question ended, given that the speech engine confirmed it at
    /// `committedAt` after `silence` seconds of quiet. Uses the mic's own last
    /// voiced moment when it's plausible; otherwise the engine's silence window.
    static func questionEnded(lastVoiceAt: Double?, committedAt: Double, silence: Double) -> Double {
        let fallback = committedAt - silence
        guard let v = lastVoiceAt, v <= committedAt - 0.15, v >= committedAt - 3.0 else { return fallback }
        return v
    }
}
