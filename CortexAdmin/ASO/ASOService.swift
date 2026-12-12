import Foundation

/// Admin-side client for ASO Intelligence. Reads/writes the aso_* tables with the
/// signed-in admin's JWT (RLS: admins only) via the shared `SupabaseService.send`,
/// and asks the `aso-check` edge function to refresh. The app never calls Apple
/// itself — every iTunes Search API request happens on the backend.
@MainActor
final class ASOService: ObservableObject {
    static let shared = ASOService()
    private init() {}

    private var sb: SupabaseService { .shared }

    @Published private(set) var config: ASOConfig?
    @Published private(set) var stats: [ASOStat] = []
    @Published private(set) var keywords: [ASOKeyword] = []
    @Published private(set) var categories: [ASOCategory] = []
    @Published private(set) var countries: [ASOCountry] = []
    @Published private(set) var competitors: [ASOCompetitor] = []
    @Published private(set) var competitorPositions: [ASOCompetitorPosition] = []
    @Published private(set) var discovered: [ASODiscoveredApp] = []
    @Published private(set) var runs: [ASORun] = []
    @Published private(set) var loading = false
    @Published var loadError: String?

    enum RefreshState: Equatable {
        case idle
        case running(done: Int, remaining: Int?)
        case finished(String)
        case failed(String)
    }
    @Published private(set) var refresh: RefreshState = .idle
    var isRefreshing: Bool { if case .running = refresh { return true }; return false }

    // MARK: - Derived

    /// Stats for enabled keywords in enabled countries — what the dashboard counts.
    var activeStats: [ASOStat] { stats.filter { $0.enabled && $0.countryEnabled } }
    var enabledCountries: [ASOCountry] { countries.filter(\.enabled) }
    func category(_ id: String?) -> ASOCategory? { categories.first { $0.id == id } }
    func country(_ code: String) -> ASOCountry? { countries.first { $0.code == code } }

    // MARK: - HTTP helpers

    private let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase; return d
    }()

    private func get<T: Decodable>(_ path: String, as: T.Type = T.self) async throws -> T {
        let (data, _) = try await sb.send(method: "GET", path: "rest/v1/\(path)", admin: true)
        return try decoder.decode(T.self, from: data)
    }

    @discardableResult
    private func write(_ method: String, _ path: String, _ body: Any? = nil,
                       representation: Bool = false, upsert: Bool = false) async throws -> Data {
        guard sb.isAdminSignedIn else { throw SupabaseService.SBError.notSignedIn }
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        var prefer = [representation ? "return=representation" : "return=minimal"]
        if upsert { prefer.append("resolution=merge-duplicates") }
        let (out, _) = try await sb.send(method: method, path: "rest/v1/\(path)", body: data, admin: true,
                                         extraHeaders: ["Prefer": prefer.joined(separator: ",")])
        return out
    }

    private static func enc(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+,()"))) ?? s
    }

    /// Turn a PostgREST error into something readable (e.g. duplicate keyword).
    static func message(for error: Error) -> String {
        if case let SupabaseService.SBError.http(code, body)? = error as? SupabaseService.SBError {
            if body.contains("23505") || body.contains("duplicate key") { return "That already exists." }
            if let d = body.data(using: .utf8),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                if let e = o["error"] as? String { return e }
                if let m = o["message"] as? String { return m }
            }
            if code == 401 || code == 403 { return "Admins only — sign in under Cloud sync." }
        }
        return error.localizedDescription
    }

    // MARK: - Load

    func loadAll() async {
        guard sb.isAdminSignedIn else { loadError = "Sign in under Cloud sync to use ASO Intelligence."; return }
        loading = true; loadError = nil
        defer { loading = false }
        do {
            async let cfg: [ASOConfig] = get("aso_config?select=app_track_id,app_name,results_limit")
            async let st: [ASOStat] = get("aso_keyword_stats?select=*&order=keyword.asc")
            async let kw: [ASOKeyword] = get("aso_keywords?select=id,keyword,category_id,enabled,notes,last_checked_at,aso_keyword_countries(country_code)&order=keyword.asc")
            async let cat: [ASOCategory] = get("aso_categories?select=id,name,sort_order&order=sort_order.asc,name.asc")
            async let co: [ASOCountry] = get("aso_countries?select=code,name,enabled,sort_order&order=sort_order.asc,code.asc")
            async let comp: [ASOCompetitor] = get("aso_competitors?select=id,track_id,name,developer,artwork_url,store_url,notes&order=name.asc.nullslast")
            async let cl: [ASOCompetitorPosition] = get("aso_competitor_latest?select=*")
            async let disc: [ASODiscoveredApp] = get("aso_discovered_apps?select=*&order=appearances.desc,best_position.asc&limit=60")
            async let rn: [ASORun] = get("aso_runs?select=*&order=started_at.desc&limit=30")
            (config, stats, keywords, categories, countries, competitors, competitorPositions, discovered, runs) =
                try await (cfg.first, st, kw, cat, co, comp, cl, disc, rn)
        } catch {
            loadError = Self.message(for: error)
        }
    }

    func history(keywordId: String, days: Int) async throws -> [ASOHistoryPoint] {
        let since = Calendar(identifier: .gregorian).date(byAdding: .day, value: -days, to: Date()) ?? Date()
        let day = since.formatted(.iso8601.year().month().day())
        return try await get("aso_rankings?select=country_code,collected_on,checked_at,status,position,result_count&keyword_id=eq.\(keywordId)&status=neq.ERROR&collected_on=gte.\(day)&order=collected_on.asc")
    }

    func latestResults(keywordId: String) async throws -> [ASOLatest] {
        try await get("aso_latest_rankings?select=*&keyword_id=eq.\(keywordId)")
    }

    // MARK: - Keywords

    func saveKeyword(id: String?, keyword: String, categoryId: String?, enabled: Bool,
                     notes: String, countries: Set<String>) async throws {
        let row: [String: Any] = [
            "keyword": keyword.trimmed,
            "category_id": categoryId ?? NSNull(),
            "enabled": enabled,
            "notes": notes.trimmed.isEmpty ? NSNull() : notes.trimmed,
        ]
        let keywordId: String
        if let id {
            try await write("PATCH", "aso_keywords?id=eq.\(id)", row)
            keywordId = id
        } else {
            let data = try await write("POST", "aso_keywords?select=id", [row], representation: true)
            guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  let newId = rows.first?["id"] as? String else { throw SupabaseService.SBError.badJSON }
            keywordId = newId
        }
        // Replace the country assignments.
        try await write("DELETE", "aso_keyword_countries?keyword_id=eq.\(keywordId)")
        if !countries.isEmpty {
            try await write("POST", "aso_keyword_countries",
                            countries.sorted().map { ["keyword_id": keywordId, "country_code": $0] })
        }
        await loadAll()
    }

    func setKeywordEnabled(_ id: String, _ enabled: Bool) async throws {
        try await write("PATCH", "aso_keywords?id=eq.\(id)", ["enabled": enabled])
        await loadAll()
    }

    func deleteKeyword(_ id: String) async throws {
        try await write("DELETE", "aso_keywords?id=eq.\(id)")
        await loadAll()
    }

    // MARK: - Categories

    func saveCategory(id: String?, name: String) async throws {
        if let id {
            try await write("PATCH", "aso_categories?id=eq.\(id)", ["name": name.trimmed])
        } else {
            let next = (categories.map(\.sortOrder).max() ?? 0) + 10
            try await write("POST", "aso_categories", [["name": name.trimmed, "sort_order": next]])
        }
        await loadAll()
    }

    func deleteCategory(_ id: String) async throws {
        try await write("DELETE", "aso_categories?id=eq.\(id)")
        await loadAll()
    }

    // MARK: - Countries

    func addCountry(code: String, name: String) async throws {
        let c = code.trimmed.lowercased()
        guard c.range(of: "^[a-z]{2}$", options: .regularExpression) != nil else {
            throw SupabaseService.SBError.badRequest("Use a two-letter ISO country code, e.g. DE or NZ.")
        }
        let next = (countries.map(\.sortOrder).max() ?? 0) + 10
        try await write("POST", "aso_countries", [["code": c, "name": name.trimmed, "sort_order": next]])
        await loadAll()
    }

    func setCountryEnabled(_ code: String, _ enabled: Bool) async throws {
        try await write("PATCH", "aso_countries?code=eq.\(code)", ["enabled": enabled])
        await loadAll()
    }

    /// Track a keyword in a country (used when a new country is added).
    func assignCountryToAllKeywords(_ code: String) async throws {
        guard !keywords.isEmpty else { return }
        try await write("POST", "aso_keyword_countries?on_conflict=keyword_id,country_code",
                        keywords.map { ["keyword_id": $0.id, "country_code": code] }, upsert: true)
        await loadAll()
    }

    // MARK: - Competitors

    func addCompetitor(trackId: Int64, name: String? = nil, developer: String? = nil,
                       icon: String? = nil, notes: String? = nil) async throws {
        var row: [String: Any] = ["track_id": trackId]
        if let name { row["name"] = name }
        if let developer { row["developer"] = developer }
        if let icon { row["artwork_url"] = icon }
        if let notes, !notes.trimmed.isEmpty { row["notes"] = notes.trimmed }
        row["store_url"] = "https://apps.apple.com/app/id\(trackId)"
        try await write("POST", "aso_competitors", [row])
        await loadAll()
    }

    func deleteCompetitor(_ id: String) async throws {
        try await write("DELETE", "aso_competitors?id=eq.\(id)")
        await loadAll()
    }

    // MARK: - Manual refresh (backend does the Apple calls)

    /// Asks `aso-check` to refresh, continuing across calls until nothing is left.
    /// Scope: everything enabled, one keyword, and/or one country.
    func refreshNow(keywordId: String? = nil, countryCode: String? = nil) async {
        guard !isRefreshing else { return }
        guard sb.isAdminSignedIn else { refresh = .failed("Sign in under Cloud sync first."); return }
        let since = Date().ISO8601Format()
        var done = 0
        refresh = .running(done: 0, remaining: nil)
        var body: [String: Any] = ["trigger": "manual", "since": since]
        if let keywordId { body["keyword_id"] = keywordId }
        if let countryCode { body["country_code"] = countryCode }
        var failed = 0
        do {
            for _ in 0..<40 {   // hard stop; each call covers ~14 checks
                let data = try JSONSerialization.data(withJSONObject: body)
                let (out, _) = try await sb.send(method: "POST", path: "functions/v1/aso-check", body: data, admin: true)
                let o = (try? JSONSerialization.jsonObject(with: out) as? [String: Any]) ?? [:]
                let processed = o["processed"] as? Int ?? 0
                let remaining = o["remaining"] as? Int ?? 0
                failed += o["failed"] as? Int ?? 0
                done += processed
                refresh = .running(done: done, remaining: remaining)
                if remaining == 0 || processed == 0 { break }
                if let note = o["note"] as? String, note.hasPrefix("Apple") {
                    refresh = .failed("\(note). \(done) checked so far.")
                    await loadAll(); return
                }
            }
            refresh = .finished(done == 0 ? "Everything was already up to date."
                : "Checked \(done) keyword–country pair\(done == 1 ? "" : "s")\(failed > 0 ? " · \(failed) failed (see Run log)" : "").")
        } catch {
            refresh = .failed(Self.message(for: error))
        }
        await loadAll()
    }

    func clearRefreshMessage() { if !isRefreshing { refresh = .idle } }
}
