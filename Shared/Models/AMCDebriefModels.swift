import Foundation

// =============================================================================
// AMC exam mode — the detailed debrief (result.debrief + result.timing), written
// by the server after marking: Where you lost points, Time management & fluency,
// and the Australian clinical practice perspective. See
// supabase/functions/_shared/amc/debrief.ts and timing.ts.
// =============================================================================

enum AMCSeverity: String { case critical, major, minor
    var label: String { self == .critical ? "CRITICAL ERROR" : self == .major ? "MAJOR ERROR" : "MINOR ERROR" }
}

enum AMCLostKind: String { case notDone = "not_done", inadequate, poorlyCommunicated = "poorly_communicated"
    var label: String { self == .notDone ? "Not done" : self == .inadequate ? "Done partly" : "Worded poorly" }
}

struct AMCLostPoint: Identifiable {
    let id = UUID()
    let domain: String
    let title: String
    let severity: AMCSeverity
    let kind: AMCLostKind
    let missed: String
    let why: String
    let nextTime: String
    let evidence: String
}

struct AMCFluency {
    let rating: Int
    let strengths: [String]
    let improve: [String]
    let recommendation: String
    let examples: [(quote: String, note: String)]
}

enum AMCPracticeArea: String {
    case patientSafety = "patient_safety", communication = "communication_cultural_safety",
         evidence = "evidence_based_management", followUp = "follow_up", professionalism
    var label: String {
        switch self {
        case .patientSafety: return "Patient safety"
        case .communication: return "Communication & cultural safety"
        case .evidence: return "Evidence-based management"
        case .followUp: return "Follow-up & continuity of care"
        case .professionalism: return "Professionalism & ethics"
        }
    }
    var symbol: String {
        switch self {
        case .patientSafety: return "cross.case.fill"
        case .communication: return "bubble.left.and.bubble.right.fill"
        case .evidence: return "books.vertical.fill"
        case .followUp: return "calendar.badge.clock"
        case .professionalism: return "person.badge.shield.checkmark.fill"
        }
    }
}

enum AMCPerformance: String { case demonstrated, partial, notDemonstrated = "not_demonstrated"
    var label: String { self == .demonstrated ? "Demonstrated" : self == .partial ? "Partly" : "Not shown" }
}

struct AMCPracticePoint: Identifiable {
    let id = UUID()
    let area: AMCPracticeArea
    let consideration: String
    let expected: String
    let performance: AMCPerformance
    let why: String
    let improve: String
    let source: String
}

struct AMCDebrief {
    let lostPoints: [AMCLostPoint]
    let timeFeedback: String
    let fluency: AMCFluency?
    let practice: [AMCPracticePoint]

    /// Only a finished debrief (status "ready") parses.
    init?(_ d: [String: Any]?) {
        guard let d, d["status"] as? String == "ready" else { return nil }
        let s = { (o: [String: Any], k: String) in (o[k] as? String) ?? "" }
        lostPoints = (d["lost_points"] as? [[String: Any]] ?? []).map {
            AMCLostPoint(domain: s($0, "domain"), title: s($0, "title"),
                         severity: AMCSeverity(rawValue: s($0, "severity")) ?? .minor,
                         kind: AMCLostKind(rawValue: s($0, "kind")) ?? .notDone,
                         missed: s($0, "missed"), why: s($0, "why"), nextTime: s($0, "next_time"), evidence: s($0, "evidence"))
        }
        timeFeedback = d["time_feedback"] as? String ?? ""
        if let f = d["fluency"] as? [String: Any], let r = (f["rating"] as? Int) ?? (f["rating"] as? Double).map({ Int($0) }) {
            fluency = AMCFluency(rating: r, strengths: f["strengths"] as? [String] ?? [], improve: f["improve"] as? [String] ?? [],
                                 recommendation: f["recommendation"] as? String ?? "",
                                 examples: (f["examples"] as? [[String: Any]] ?? []).map { (s($0, "quote"), s($0, "note")) })
        } else { fluency = nil }
        practice = (d["australian_practice"] as? [[String: Any]] ?? []).compactMap {
            guard let a = AMCPracticeArea(rawValue: s($0, "area")) else { return nil }
            return AMCPracticePoint(area: a, consideration: s($0, "consideration"), expected: s($0, "expected"),
                                    performance: AMCPerformance(rawValue: s($0, "performance")) ?? .partial,
                                    why: s($0, "why"), improve: s($0, "improve"), source: s($0, "source"))
        }
    }
}

/// Measured timing (never estimated): see _shared/amc/timing.ts.
struct AMCTiming {
    struct Part: Identifiable {
        var id: Int { index }
        let index: Int
        let label: String
        let allotted: Double
        let used: Double?
        let unused: Double?
        let ended: String?
        let speaking, typing, replies, thinking, unproductive: Double
        let measured: Bool
        /// Time spent on the task itself (talking, listening, natural gaps, thinking).
        var productive: Double { max(0, (used ?? 0) - unproductive) }
    }
    struct Pause: Identifiable {
        let id = UUID()
        let taskIndex: Int
        let at: Double
        let seconds: Double
        let kind: String
        let unproductive: Bool
        let before: String
    }
    let measured: Bool
    let limits: [String]
    let totalAllotted: Double
    let parts: [Part]
    let pauses: [Pause]
    let voiceLines: Int
    let typedLines: Int
    let wpm: Int?
    let fillers: Int
    let fillerTop: [(String, Int)]
    let repeats: Int
    let longUtterances: Int

    init?(_ d: [String: Any]?) {
        guard let d else { return nil }
        let n = { (o: [String: Any], k: String) -> Double? in (o[k] as? Double) ?? (o[k] as? Int).map(Double.init) }
        measured = d["measured"] as? Bool ?? false
        limits = d["limits"] as? [String] ?? []
        totalAllotted = n(d, "total_allotted") ?? 0
        parts = (d["parts"] as? [[String: Any]] ?? []).map {
            Part(index: $0["index"] as? Int ?? 0, label: $0["label"] as? String ?? "", allotted: n($0, "allotted") ?? 0,
                 used: n($0, "used"), unused: n($0, "unused"), ended: $0["ended"] as? String,
                 speaking: n($0, "speaking") ?? 0, typing: n($0, "typing") ?? 0, replies: n($0, "replies") ?? 0,
                 thinking: n($0, "thinking") ?? 0, unproductive: n($0, "unproductive") ?? 0,
                 measured: $0["measured"] as? Bool ?? false)
        }
        pauses = (d["pauses"] as? [[String: Any]] ?? []).map {
            Pause(taskIndex: $0["task_index"] as? Int ?? 0, at: n($0, "at") ?? 0, seconds: n($0, "seconds") ?? 0,
                  kind: $0["kind"] as? String ?? "", unproductive: ($0["class"] as? String) == "unproductive",
                  before: $0["before"] as? String ?? "")
        }
        let sp = d["speech"] as? [String: Any] ?? [:]
        voiceLines = sp["voice_lines"] as? Int ?? 0
        typedLines = sp["typed_lines"] as? Int ?? 0
        wpm = sp["wpm"] as? Int
        let f = sp["fillers"] as? [String: Any] ?? [:]
        fillers = f["count"] as? Int ?? 0
        fillerTop = (f["top"] as? [[Any]] ?? []).compactMap { a in
            guard a.count == 2, let w = a[0] as? String, let c = a[1] as? Int else { return nil }
            return (w, c)
        }
        repeats = sp["repeats"] as? Int ?? 0
        longUtterances = sp["long_utterances"] as? Int ?? 0
    }

    var unproductiveTotal: Double { parts.reduce(0) { $0 + $1.unproductive } }
    var unusedTotal: Double { parts.reduce(0) { $0 + ($1.unused ?? 0) } }
    var unproductivePauses: [Pause] { pauses.filter(\.unproductive) }
}

// MARK: - Insights learning plan (amc-insights; written by AI, checked on the server)

struct AMCDomainPlan {
    struct Item: Identifiable { let id = UUID(); let text: String; let stations: [String] }
    struct Improve: Identifiable { let id = UUID(); let title, detail, why, how: String; let stations: [String] }
    struct Recurring: Identifiable { let id = UUID(); let text: String; let count: Int }
    let key: String
    let overview: String
    let strengths: [Item]
    let improve: [Improve]
    let recurring: [Recurring]
    let strategy: [String]
    let practiceTopics: [String]

    init?(_ d: [String: Any]) {
        guard let key = d["key"] as? String, !key.isEmpty else { return nil }
        self.key = key
        let s = { (o: [String: Any], k: String) in (o[k] as? String) ?? "" }
        let st = { (o: [String: Any]) in o["stations"] as? [String] ?? [] }
        overview = s(d, "overview")
        strengths = (d["strengths"] as? [[String: Any]] ?? []).map { Item(text: s($0, "text"), stations: st($0)) }.filter { !$0.text.isEmpty }
        improve = (d["improve"] as? [[String: Any]] ?? []).map {
            Improve(title: s($0, "title"), detail: s($0, "detail"), why: s($0, "why"), how: s($0, "how"), stations: st($0))
        }.filter { !$0.title.isEmpty }
        recurring = (d["recurring"] as? [[String: Any]] ?? []).map {
            Recurring(text: s($0, "text"), count: ($0["count"] as? Int) ?? st($0).count)
        }.filter { !$0.text.isEmpty && $0.count >= 2 }
        strategy = (d["strategy"] as? [String] ?? []).filter { !$0.isEmpty }
        practiceTopics = (d["practice_topics"] as? [String] ?? []).filter { !$0.isEmpty }
    }
}

struct AMCLearningPlan {
    let domains: [String: AMCDomainPlan]
    let attempts: Int
    let generatedAt: Date?

    init?(_ d: [String: Any]?) {
        guard let d else { return nil }
        var m: [String: AMCDomainPlan] = [:]
        for x in d["domains"] as? [[String: Any]] ?? [] { if let p = AMCDomainPlan(x) { m[p.key] = p } }
        domains = m
        attempts = d["attempts"] as? Int ?? 0
        generatedAt = (d["generated_at"] as? String).flatMap { ISO8601DateFormatter.cx.date(from: $0) }
    }
}

extension ISO8601DateFormatter {
    /// Accepts timestamps with or without fractional seconds.
    static let cx: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
}
