import Foundation

// AMC Insights: every number on the page, worked out from the player's own
// marked stations (never by AI).
//
// • Average global rating — the latest 20 marked stations (or all, if fewer).
// • Rating improvement — the latest 20 against the 20 before them; with fewer
//   than 40, equal halves of what there is (from 6 stations up).
// • Domain cards — one per domain the player has actually been marked on, in
//   the AMC registry order (Approach to patient first); a domain that isn't in
//   the registry goes after the domain it follows on its station's mark sheet
//   (never ahead of Approach to patient).
//   A domain a station didn't mark is never counted; a 0 ("not attempted") is
//   left out of the average and reported separately.
// • The level ("Needs work" … "Strong") weighs recent stations more: each older
//   station counts 15% less than the one after it, so a weakness that has since
//   been fixed fades out, while one bad station can't sink a domain.
// • Recommended stations — real published stations that mark the domain.

/// One marked station, as Insights sees it.
struct AMCRatedStation {
    struct Domain { let key: String; let name: String; let score: Int }
    struct Step { let domain: String; let text: String; let observed: Bool }
    let attemptId: String
    let stationId: String
    let markedAt: Date
    let global: Int
    /// In mark-sheet order.
    let domains: [Domain]
    let steps: [Step]
}

enum AMCInsightsMath {
    /// The AMC domain registry, in the order the mark sheets use (Approach first).
    static let registry = [
        "approach", "history", "exam_choice", "exam_accuracy", "equipment", "procedure",
        "explain_procedure", "commentary", "investigations_choice", "investigations_interpretation",
        "diagnosis", "management", "counselling",
    ]
    static let window = 20
    static let minForTrend = 6
    /// A change smaller than this (either way) shows as "no real change".
    static let flatBand = 0.2
    static let passMark = 4.0
    /// Weight of each older station relative to the next newer one.
    static let recencyDecay = 0.85

    static func newestFirst(_ xs: [AMCRatedStation]) -> [AMCRatedStation] {
        xs.filter { $0.global >= 1 && $0.global <= 7 }.sorted { $0.markedAt > $1.markedAt }
    }

    // MARK: Global rating

    struct RatingAverage: Equatable { let average: Double; let count: Int }

    /// Average global rating of the latest 20 marked stations (fewer if that's all there is).
    static func averageGlobal(_ xs: [AMCRatedStation]) -> RatingAverage? {
        let last = Array(newestFirst(xs).prefix(window))
        guard !last.isEmpty else { return nil }
        return RatingAverage(average: mean(last.map { Double($0.global) }), count: last.count)
    }

    enum Direction: Equatable { case up, down, flat }
    struct Improvement: Equatable {
        let delta: Double
        /// Stations in each of the two groups compared.
        let groupSize: Int
        var direction: Direction { delta >= flatBand ? .up : delta <= -flatBand ? .down : .flat }
    }
    enum ImprovementResult: Equatable { case value(Improvement), needMore(Int) }

    /// Latest 20 vs the 20 before them; with fewer than 40, the latest half vs
    /// the half before it. Fewer than 6 stations: how many more are needed.
    static func improvement(_ xs: [AMCRatedStation]) -> ImprovementResult {
        let s = newestFirst(xs)
        guard s.count >= minForTrend else { return .needMore(minForTrend - s.count) }
        let k = min(window, s.count / 2)
        let recent = s.prefix(k).map { Double($0.global) }
        let before = s.dropFirst(k).prefix(k).map { Double($0.global) }
        return .value(Improvement(delta: mean(recent) - mean(Array(before)), groupSize: k))
    }

    // MARK: Domains

    enum Level: String, Equatable {
        case strong = "Strong", passing = "Passing", borderline = "Borderline", needsWork = "Needs work"
        static func of(_ score: Double) -> Level {
            score >= 5 ? .strong : score >= 4 ? .passing : score >= 3 ? .borderline : .needsWork
        }
    }

    struct Repeat: Equatable { let text: String; let count: Int }

    struct DomainStat: Equatable {
        let key: String
        let name: String
        /// Plain average of the attempted scores (1–7).
        let average: Double?
        /// Stations that marked this domain and where it was attempted.
        let count: Int
        /// Stations that marked it but it wasn't attempted (scored 0).
        let notAttempted: Int
        /// Recency-weighted score (each older station counts 15% less) — drives the level.
        let current: Double?
        let trend: Direction?
        /// Key steps in this domain missed in 2+ stations (same wording).
        let repeats: [Repeat]
        var level: Level? { current.map(Level.of) }
        var earlyRead: Bool { count < 3 }
    }

    /// Not cards of their own: patient safety and communication are part of Approach
    /// to patient, and time management is never in Insights (same list as the server).
    static let foldedOrExcluded: Set<String> = [
        "patient_safety", "safety", "communication", "communication_skills", "communication_cultural_safety",
        "time_management", "timing", "time",
    ]

    static func domains(_ xs: [AMCRatedStation]) -> [DomainStat] {
        let s = newestFirst(xs)
        var names: [String: String] = [:]
        var scores: [String: [Int]] = [:]          // newest first, includes 0s
        for st in s {
            for d in st.domains where !d.key.isEmpty && !foldedOrExcluded.contains(d.key) {
                if names[d.key] == nil { names[d.key] = d.name }
                scores[d.key, default: []].append(d.score)
            }
        }
        let keys = order(Array(scores.keys), sheets: s.map { $0.domains.map(\.key) })
        return keys.map { key in
            let all = scores[key] ?? []
            let tried = all.filter { $0 > 0 }.map(Double.init)
            var weighted: Double?
            if !tried.isEmpty {
                let w = tried.indices.map { pow(recencyDecay, Double($0)) }
                weighted = zip(tried, w).map(*).reduce(0, +) / w.reduce(0, +)
            }
            var trend: Direction?
            if tried.count >= 4 {
                let k = min(5, tried.count / 2)
                let d = mean(Array(tried.prefix(k))) - mean(Array(tried.dropFirst(k).prefix(k)))
                trend = d >= 0.5 ? .up : d <= -0.5 ? .down : .flat
            }
            var missed: [String: Set<String>] = [:]
            for st in s { for step in st.steps where step.domain == key && !step.observed {
                missed[step.text, default: []].insert(st.attemptId)
            } }
            let repeats = missed.filter { $0.value.count >= 2 }
                .map { Repeat(text: $0.key, count: $0.value.count) }
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.text < $1.text }
            return DomainStat(key: key, name: names[key] ?? key,
                              average: tried.isEmpty ? nil : mean(tried), count: tried.count,
                              notAttempted: all.count - tried.count, current: weighted,
                              trend: trend, repeats: Array(repeats.prefix(5)))
        }
    }

    /// Registry order (Approach always first); an unknown key goes right after the
    /// registry domain it follows on a mark sheet, else just before the one it
    /// precedes, else last.
    static func order(_ keys: [String], sheets: [[String]]) -> [String] {
        func rank(_ k: String) -> Double {
            if let i = registry.firstIndex(of: k) { return Double(i) }
            for sheet in sheets {
                guard let at = sheet.firstIndex(of: k) else { continue }
                for j in stride(from: at - 1, through: 0, by: -1) {
                    if let p = registry.firstIndex(of: sheet[j]) { return Double(p) + 0.5 }
                }
                // Nothing known before it: just before the next known one, but
                // never ahead of Approach to patient.
                for j in (at + 1)..<sheet.count {
                    if let p = registry.firstIndex(of: sheet[j]) { return max(0.5, Double(p) - 0.5) }
                }
            }
            return Double(registry.count)
        }
        return keys.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0 < $1 }
    }

    // MARK: Recommended stations

    struct StationOption { let id: String; let title: String; let domains: [String]; let coreDomains: [String] }

    /// Published stations that mark `domain`: where it's a core domain first,
    /// then never-done ones, then the lowest best rating. At most `limit`.
    static func recommend(domain: String, stations: [StationOption], best: [String: Int], limit: Int = 3) -> [StationOption] {
        stations.filter { $0.domains.contains(domain) }
            .sorted { a, b in
                let ca = a.coreDomains.contains(domain), cb = b.coreDomains.contains(domain)
                if ca != cb { return ca }
                let ba = best[a.id], bb = best[b.id]
                if (ba == nil) != (bb == nil) { return ba == nil }
                if let ba, let bb, ba != bb { return ba < bb }
                return a.title < b.title
            }
            .prefix(limit).map { $0 }
    }

    /// The core domains of each predominant assessment area (as the marking uses them).
    static func coreDomains(focus: String) -> [String] {
        switch focus {
        case "history_taking": return ["history"]
        case "examination": return ["exam_choice", "exam_accuracy", "commentary"]
        case "diagnostic_formulation": return ["diagnosis", "investigations_interpretation"]
        case "management_counselling": return ["management", "counselling"]
        default: return []
        }
    }

    static func mean(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }
}
