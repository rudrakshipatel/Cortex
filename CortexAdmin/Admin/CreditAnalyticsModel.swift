import Foundation

/// Credit Analytics: what `admin_credit_analytics(p_days)` returns, and the sums the
/// screen shows. Foundation only, so Tests/run_harness.sh can check it.
///
/// Two windows, never mixed: everything is the last `days` × 24 hours, except
/// `subscribers` (right now) and `cycle` (each subscriber's own current credit month).
struct CreditAnalytics: Decodable, Equatable {
    /// paying: paid store subscriptions. trial: on a free trial. granted: Pro without an
    /// end date, i.e. switched on by hand.
    struct Subscribers: Decodable, Equatable { let paying, trial, granted: Int }
    struct Consumed: Decodable, Equatable { let total, topup, paying, trial, granted, ended: Double }
    struct Providers: Decodable, Equatable { let gemini, elevenlabs, openai, other: Double }
    struct Allocated: Decodable, Equatable { let total, trial: Double; let grants: Int }
    struct TopUps: Decodable, Equatable { let count: Int; let credits: Double }
    struct Cycle: Decodable, Equatable {
        let allocated, used: Double
        let heavy, active, moderate, light, inactive: Int
    }

    let days: Int
    let from: String
    let firstCharge: String?
    let subscribers: Subscribers
    let consumed: Consumed
    let providers: Providers
    let allocated: Allocated
    let topups: TopUps
    let adjustments: Double
    let cycle: Cycle

    enum CodingKeys: String, CodingKey {
        case days, from, subscribers, consumed, providers, allocated, topups, adjustments, cycle
        case firstCharge = "first_charge"
    }

    /// Consumed ÷ allocated in the same rolling period. Nil when nothing was allocated.
    var consumptionRate: Double? { Self.percent(consumed.total, of: allocated.total) }
    var cycleRate: Double? { Self.percent(cycle.used, of: cycle.allocated) }

    /// Charges began after this period did, so a longer period can't show more.
    var chargesStartedInPeriod: Date? {
        guard let first = Self.date(firstCharge), let start = Self.date(from), first > start else { return nil }
        return first
    }

    // MARK: Rows

    enum Provider: String, CaseIterable { case gemini, elevenlabs, openai, other }
    struct ProviderRow: Equatable { let provider: Provider; let credits: Double; let percent: Double }

    /// Always the three providers; Other only when there is something in it.
    var providerRows: [ProviderRow] {
        let p = providers
        return [(Provider.gemini, p.gemini), (.elevenlabs, p.elevenlabs), (.openai, p.openai), (.other, p.other)]
            .filter { $0.0 != .other || $0.1 >= 0.01 }
            .map { ProviderRow(provider: $0.0, credits: $0.1, percent: Self.percent($0.1, of: consumed.total) ?? 0) }
    }

    enum Category: String, CaseIterable {
        case heavy = "Heavy", active = "Active", moderate = "Moderate", light = "Light", inactive = "Inactive"
        var range: String {
            switch self {
            case .heavy: return "80–100%"
            case .active: return "50–79%"
            case .moderate: return "20–49%"
            case .light: return "1–19%"
            case .inactive: return "0%"
            }
        }
        var about: String {
            switch self {
            case .heavy: return "Subscribers who have consumed most or all of their monthly credit allocation."
            case .active: return "Subscribers with regular and substantial credit consumption."
            case .moderate: return "Subscribers with moderate credit consumption."
            case .light: return "Subscribers who consume credits occasionally."
            case .inactive: return "Subscribers who have not consumed any credits during their current billing cycle."
            }
        }
    }
    struct CategoryRow: Equatable { let category: Category; let count: Int; let percent: Double }

    var categoryRows: [CategoryRow] {
        let counts: [(Category, Int)] = [(.heavy, cycle.heavy), (.active, cycle.active), (.moderate, cycle.moderate),
                                         (.light, cycle.light), (.inactive, cycle.inactive)]
        let total = Double(counts.reduce(0) { $0 + $1.1 })
        return counts.map { CategoryRow(category: $0.0, count: $0.1, percent: Self.percent(Double($0.1), of: total) ?? 0) }
    }

    // MARK: Numbers

    static func percent(_ part: Double, of whole: Double) -> Double? { whole > 0 ? 100 * part / whole : nil }

    private static let locale = Locale(identifier: "en_US")

    /// 13,050 · 222.1 · 0.4 — a decimal only below 1,000.
    static func credits(_ v: Double) -> String {
        if v > 0, v < 0.05 { return "<0.1" }
        return v.formatted(.number.precision(.fractionLength(0...(abs(v) < 999.95 ? 1 : 0))).locale(locale))
    }
    /// What credits are worth: 100 credits = $1. Not what the providers charge Curion.
    static func value(_ credits: Double) -> String {
        if credits > 0, credits < 0.5 { return "<$0.01" }
        return (credits / 100).formatted(.currency(code: "USD").locale(locale))
    }
    static func percentText(_ v: Double?) -> String {
        guard let v else { return "—" }
        if v > 0, v < 0.05 { return "<0.1%" }
        return v.formatted(.number.precision(.fractionLength(0...1)).locale(locale)) + "%"
    }

    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s.replacingOccurrences(of: "\\.\\d+", with: "", options: .regularExpression))
    }

    /// The server's answer to a failed call, in plain words.
    static func problem(status: Int, body: String) -> String {
        if body.contains("PGRST202") || status == 404 {
            return "The Credit Analytics database update hasn't been applied to this server yet."
        }
        if body.contains("admin_only") { return "Only Curion admins can see this. Sign in with an admin account under Cloud sync." }
        return "The server couldn't work out the figures (error \(status)). Pull down to try again."
    }
}
