import Foundation

// MARK: - ASO Intelligence models (admin only)
//
// Rows decoded from the aso_* tables / views (see supabase/aso.sql). Decoded with
// `.convertFromSnakeCase`; timestamps stay strings and are parsed on demand.
//
// "Position" everywhere means Curion's 1-based index in Apple's iTunes Search API
// results (entity=software, limit 200) at check time. NOT_FOUND = not in them.

struct ASOConfig: Decodable {
    let appTrackId: Int64
    let appName: String
    let resultsLimit: Int
}

struct ASOCountry: Codable, Identifiable, Hashable {
    var code: String
    var name: String
    var enabled: Bool
    var sortOrder: Int
    var id: String { code }
    var label: String { code.uppercased() }
    /// Regional-indicator flag for an ISO 3166-1 alpha-2 code.
    var flag: String { ASOFormat.flag(code) }
}

struct ASOCategory: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var sortOrder: Int
}

struct ASOKeyword: Decodable, Identifiable, Hashable {
    let id: String
    var keyword: String
    var categoryId: String?
    var enabled: Bool
    var notes: String?
    var lastCheckedAt: String?
    var countries: [String]

    private struct CC: Decodable, Hashable { let countryCode: String }
    private enum CodingKeys: String, CodingKey {
        case id, keyword, categoryId, enabled, notes, lastCheckedAt, asoKeywordCountries
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        keyword = try c.decode(String.self, forKey: .keyword)
        categoryId = try c.decodeIfPresent(String.self, forKey: .categoryId)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        lastCheckedAt = try c.decodeIfPresent(String.self, forKey: .lastCheckedAt)
        countries = (try c.decodeIfPresent([CC].self, forKey: .asoKeywordCountries) ?? []).map(\.countryCode)
    }
}

enum ASOStatus: String, Codable { case ranked = "RANKED", notFound = "NOT_FOUND", error = "ERROR" }

/// Direction of travel between two successful checks.
enum ASOMovement: Equatable {
    case up(Int), down(Int), same, entered, dropped, firstCheck, noData

    var isImproving: Bool { if case .up = self { return true }; return self == .entered }
    var isDeclining: Bool { if case .down = self { return true }; return self == .dropped }

    static func between(_ oldStatus: ASOStatus?, _ oldPos: Int?, _ newStatus: ASOStatus?, _ newPos: Int?) -> ASOMovement {
        guard let newStatus else { return .noData }
        guard let oldStatus else { return .firstCheck }
        switch (oldStatus, newStatus) {
        case (.ranked, .ranked):
            let d = (oldPos ?? 0) - (newPos ?? 0)
            return d > 0 ? .up(d) : d < 0 ? .down(-d) : .same
        case (.notFound, .ranked): return .entered
        case (.ranked, .notFound): return .dropped
        default: return .same
        }
    }
}

/// One keyword × country row of the `aso_keyword_stats` view.
struct ASOStat: Decodable, Identifiable, Hashable {
    let keywordId: String
    let keyword: String
    let enabled: Bool
    let categoryId: String?
    let categoryName: String?
    let countryCode: String
    let countryName: String
    let countryEnabled: Bool
    let lastCheckedAt: String?
    let currentStatus: ASOStatus?
    let currentPosition: Int?
    let currentCollectedOn: String?
    let currentCheckedAt: String?
    let currentResultCount: Int?
    let previousStatus: ASOStatus?
    let previousPosition: Int?
    let previousCollectedOn: String?
    let weekStatus: ASOStatus?
    let weekPosition: Int?
    let monthStatus: ASOStatus?
    let monthPosition: Int?
    let bestPosition: Int?
    let bestCollectedOn: String?
    let latestAttemptStatus: ASOStatus?
    let latestError: String?
    let latestAttemptAt: String?

    var id: String { "\(keywordId)-\(countryCode)" }
    var isRanked: Bool { currentStatus == .ranked }
    var isNotFound: Bool { currentStatus == .notFound }
    var change: ASOMovement { .between(previousStatus, previousPosition, currentStatus, currentPosition) }
    var weekChange: ASOMovement { weekStatus == nil ? .noData : .between(weekStatus, weekPosition, currentStatus, currentPosition) }
    var monthChange: ASOMovement { monthStatus == nil ? .noData : .between(monthStatus, monthPosition, currentStatus, currentPosition) }
    /// The latest attempt failed (data shown is from an earlier successful check).
    var lastAttemptFailed: Bool { latestAttemptStatus == .error }
}

struct ASOCompetitor: Codable, Identifiable, Hashable {
    let id: String
    var trackId: Int64
    var name: String?
    var developer: String?
    var artworkUrl: String?
    var storeUrl: String?
    var notes: String?
    var displayName: String { name ?? "App \(trackId)" }
}

struct ASORun: Decodable, Identifiable {
    struct RunError: Decodable, Hashable { let keyword: String; let country: String; let error: String; let at: String? }
    let id: String
    let trigger: String
    let status: String
    let startedAt: String
    let finishedAt: String?
    let checksAttempted: Int
    let checksRanked: Int
    let checksNotFound: Int
    let checksFailed: Int
    let remaining: Int?
    let errors: [RunError]
    let note: String?
}

struct ASOHistoryPoint: Decodable, Identifiable, Hashable {
    let countryCode: String
    let collectedOn: String
    let checkedAt: String
    let status: ASOStatus
    let position: Int?
    let resultCount: Int?
    var id: String { "\(countryCode)-\(collectedOn)" }
    var date: Date { ASOFormat.day(collectedOn) ?? .distantPast }
}

struct ASOTopApp: Decodable, Identifiable, Hashable {
    let p: Int
    let id: Int64
    let name: String?
    let developer: String?
    let icon: String?
    let genre: String?
    let rating: Double?
    let ratings: Int?
    let url: String?
}

/// Latest successful check for one keyword × country (`aso_latest_rankings`).
struct ASOLatest: Decodable, Identifiable {
    let id: String
    let keywordId: String
    let countryCode: String
    let collectedOn: String
    let checkedAt: String
    let status: ASOStatus
    let position: Int?
    let resultCount: Int?
    let topResults: [ASOTopApp]
}

/// A tracked competitor's position next to Curion's on a pair's latest check.
struct ASOCompetitorPosition: Decodable, Identifiable, Hashable {
    let competitorId: String
    let trackId: Int64
    let competitorName: String?
    let keywordId: String
    let keyword: String
    let countryCode: String
    let collectedOn: String
    let competitorPosition: Int?
    let curionStatus: ASOStatus
    let curionPosition: Int?
    var id: String { "\(competitorId)-\(keywordId)-\(countryCode)" }

    /// true = competitor above Curion, false = Curion above, nil = neither listed.
    var competitorAhead: Bool? {
        switch (competitorPosition, curionPosition) {
        case let (c?, u?): return c < u
        case (_?, nil): return true
        case (nil, _?): return false
        default: return nil
        }
    }
}

/// An app seen in the stored top results of the latest checks.
struct ASODiscoveredApp: Decodable, Identifiable, Hashable {
    let trackId: Int64
    let name: String?
    let developer: String?
    let icon: String?
    let appearances: Int
    let keywordCount: Int
    let countries: [String]
    let bestPosition: Int?
    let avgPosition: Double?
    let isTracked: Bool
    var id: Int64 { trackId }
}

// MARK: - Formatting

enum ASOFormat {
    static func flag(_ code: String) -> String {
        code.uppercased().unicodeScalars
            .compactMap { UnicodeScalar(127397 + $0.value) }
            .map(String.init).joined()
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private static let dayParser: DateFormatter = {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"; return f
    }()

    static func timestamp(_ s: String?) -> Date? {
        guard let s else { return nil }
        return isoFrac.date(from: s) ?? iso.date(from: s)
    }
    static func day(_ s: String?) -> Date? { s.flatMap { dayParser.date(from: $0) } }

    static func relative(_ s: String?) -> String {
        guard let d = timestamp(s) else { return "Never" }
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .short
        return f.localizedString(for: d, relativeTo: Date())
    }
    static func dateTime(_ s: String?) -> String {
        guard let d = timestamp(s) else { return "—" }
        return d.formatted(date: .abbreviated, time: .shortened)
    }
    static func shortDay(_ s: String?) -> String {
        guard let d = day(s) else { return "—" }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }

    /// "#4", "Not in top 200", or "—" when never checked.
    static func position(_ status: ASOStatus?, _ pos: Int?, short: Bool = false) -> String {
        switch status {
        case .ranked?:   return "#\(pos ?? 0)"
        case .notFound?: return short ? "NF" : "Not in top 200"
        default:         return "—"
        }
    }
}
