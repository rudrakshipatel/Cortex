import Foundation

// =============================================================================
// AMC exam mode — timing telemetry for the debrief's Time Management & Fluency.
//
// Times are on each part's exam clock (AMCClock: millisecond precision, the AI
// reply lag already left out). Per part: every line the candidate spoke or typed
// (start → end), every reply that played (start → end), and how the part ended.
// It's sent with the marking request and analysed on the server; it never
// changes the marks. A start that wasn't detected is sent as nil — never guessed.
//
// Pure logic. Tests: Tests/Harness/AMCTelemetryTests.swift.
// =============================================================================

struct AMCTelemetry: Codable, Equatable {
    struct Event: Codable, Equatable {
        /// "c" = the candidate spoke or typed; "r" = a reply played.
        var k: String
        var s: Double?
        var e: Double
        var typed: Bool?
        var audio: Bool?
    }
    struct Part: Codable, Equatable {
        var i: Int
        var allotted: Int
        var used: Double?
        var ended: String?
        var ev: [Event] = []
    }

    var v = 1
    var parts: [Part] = []

    private static func r(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }

    private mutating func part(_ i: Int, allotted: Int) -> Int {
        if let j = parts.firstIndex(where: { $0.i == i }) { return j }
        parts.append(Part(i: i, allotted: allotted))
        return parts.count - 1
    }

    /// Something the candidate said / typed.
    mutating func candidate(part i: Int, allotted: Int, start: Double?, end: Double, typed: Bool) {
        let j = part(i, allotted: allotted)
        let s = start.flatMap { $0 <= end && $0 >= 0 ? Self.r($0) : nil }
        parts[j].ev.append(Event(k: "c", s: s, e: Self.r(max(0, end)), typed: typed ? true : nil))
    }

    /// Remove the candidate's line that ended at `end` (the server never got it).
    mutating func dropCandidate(part i: Int, end: Double) {
        guard let j = parts.firstIndex(where: { $0.i == i }),
              let k = parts[j].ev.lastIndex(where: { $0.k == "c" && $0.e == Self.r(max(0, end)) }) else { return }
        parts[j].ev.remove(at: k)
    }

    /// A reply started playing (or, with `audio: false`, arrived as text only).
    @discardableResult
    mutating func replyStarted(part i: Int, allotted: Int, at t: Double, audio: Bool = true) -> Int {
        let j = part(i, allotted: allotted)
        parts[j].ev.append(Event(k: "r", s: Self.r(max(0, t)), e: Self.r(max(0, t)), audio: audio))
        return parts[j].ev.count - 1
    }

    mutating func replyEnded(part i: Int, id: Int, at t: Double) {
        guard let j = parts.firstIndex(where: { $0.i == i }), parts[j].ev.indices.contains(id),
              parts[j].ev[id].k == "r" else { return }
        parts[j].ev[id].e = Self.r(max(parts[j].ev[id].s ?? 0, t))
    }

    /// The part is over: `used` seconds on its clock; ended by "time", "next" or "finish".
    mutating func endPart(_ i: Int, allotted: Int, used: Double, ended: String) {
        let j = part(i, allotted: allotted)
        guard parts[j].used == nil else { return }
        parts[j].used = Self.r(min(Double(allotted), max(0, used)))
        parts[j].ended = ended
    }

    /// JSON object for the marking request.
    var payload: [String: Any]? {
        guard !parts.isEmpty, let d = try? JSONEncoder().encode(self) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    // Saved per attempt, so a station resumed after the app was closed keeps its timing.
    private static func key(_ attemptId: String) -> String { "cx.amcTelemetry.\(attemptId)" }
    static func load(_ attemptId: String) -> AMCTelemetry? {
        UserDefaults.standard.data(forKey: key(attemptId)).flatMap { try? JSONDecoder().decode(AMCTelemetry.self, from: $0) }
    }
    func save(_ attemptId: String) {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key(attemptId)) }
    }
    static func clear(_ attemptId: String) { UserDefaults.standard.removeObject(forKey: key(attemptId)) }
}
