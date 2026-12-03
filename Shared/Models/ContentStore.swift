import SwiftUI

// MARK: - Admin-uploaded content models

/// A clinical case scheduled to be the Daily Case on a specific calendar day.
struct DailyCase: Identifiable, Codable {
    var id = UUID()
    var clinicalCase: ClinicalCase
    var date: Date
    /// The GMT day index this case belongs to.
    var dayKey: Int { AppState.gmtDay(date) }
    var dateLabel: String {
        let f = DateFormatter(); f.timeZone = TimeZone(identifier: "GMT"); f.dateFormat = "EEE, MMM d, yyyy"
        return f.string(from: date)
    }
}

// MARK: - Content store (local JSON persistence)

/// Holds everything the admin uploads and persists it to a JSON file in the
/// app's Documents directory. Injected app-wide so Home / Learning can surface
/// uploaded content alongside the built-in seed data.
@MainActor
final class ContentStore: ObservableObject {
    @Published private(set) var clinicalCases: [ClinicalCase] = []
    /// Daily cases, each pinned to a calendar day.
    @Published private(set) var dailyCases: [DailyCase] = []
    /// Published MCQs (synced from the server via `get_mcqs`).
    @Published private(set) var mcqs: [MCQ] = []

    private struct Payload: Codable {
        var clinical: [ClinicalCase] = []
        var daily: [DailyCase] = []
        var mcqs: [MCQ]? = nil     // optional so older cache files still decode
    }

    /// Mirror the server's MCQs exactly (call only after a successful fetch).
    func setServerMCQs(_ fresh: [MCQ]) { mcqs = fresh; save() }

    /// The case scheduled for a given GMT day, if any.
    func dailyCase(forDay day: Int) -> ClinicalCase? {
        dailyCases.first { $0.dayKey == day }?.clinicalCase
    }

    /// Find a case by its **server** id — the id a shared link carries. Searches
    /// everything already downloaded (clinical and daily); returns nil if this
    /// device hasn't got that case yet, so the caller can fetch it.
    func clinicalCase(serverId id: String) -> ClinicalCase? {
        let wanted = id.lowercased()
        func matches(_ c: ClinicalCase) -> Bool { c.remote?.id.lowercased() == wanted }
        if let c = clinicalCases.first(where: matches) { return c }
        return dailyCases.map(\.clinicalCase).first(where: matches)
    }

    private let fileURL: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("cortex_content.json")
    }()

    init() { load() }

    // MARK: Mutations
    func addClinical(_ c: ClinicalCase) { clinicalCases.insert(c, at: 0); save() }
    func deleteClinical(_ c: ClinicalCase) { clinicalCases.removeAll { $0.id == c.id }; save() }
    func updateClinical(_ c: ClinicalCase) { if let i = clinicalCases.firstIndex(where: { $0.id == c.id }) { clinicalCases[i] = c; save() } }

    func addDaily(_ d: DailyCase) { dailyCases.insert(d, at: 0); save() }
    func deleteDaily(_ d: DailyCase) { dailyCases.removeAll { $0.id == d.id }; save() }
    func updateDaily(_ d: DailyCase) { if let i = dailyCases.firstIndex(where: { $0.id == d.id }) { dailyCases[i] = d; save() } }

    // MARK: Server sync (authoritative)

    /// Make the local cache mirror the authoritative server content. The freshly
    /// fetched `clinical` / `daily` cases each carry their server `remote` id.
    /// For a case still on the server we take the FRESH content (so admin edits
    /// show up) but reuse its existing *local* id, so the player's solved-state
    /// and in-flight selection stay stable. Cases deleted on the server disappear
    /// here too; brand-new cases are added. Call this only with a successful
    /// fetch — never on a network failure, or it would wrongly wipe everything.
    func setServerContent(clinical fresh: [ClinicalCase], daily freshDaily: [DailyCase]) {
        var existingID: [String: UUID] = [:]
        for c in clinicalCases { if let rid = c.remote?.id { existingID[rid] = c.id } }
        clinicalCases = fresh.map { f in
            var updated = f
            if let rid = f.remote?.id, let localID = existingID[rid] { updated.id = localID }
            return updated
        }

        var existingDailyID: [String: (day: UUID, cse: UUID)] = [:]
        for d in dailyCases { if let rid = d.clinicalCase.remote?.id { existingDailyID[rid] = (d.id, d.clinicalCase.id) } }
        dailyCases = freshDaily.map { f in
            var updated = f
            if let rid = f.clinicalCase.remote?.id, let ids = existingDailyID[rid] {
                updated.id = ids.day
                updated.clinicalCase.id = ids.cse
            }
            return updated
        }
        save()
    }

    /// Bulk-import a JSON document (see ContentImport.swift for the format).
    /// Validates every item up-front and only commits if all parse cleanly,
    /// so a single bad entry never leaves a half-finished import.
    @discardableResult
    func importJSON(_ text: String) throws -> ImportSummary {
        let trimmed = text.trimmed
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { throw ImportError.empty }

        let payload: ImportPayload
        do { payload = try JSONDecoder().decode(ImportPayload.self, from: data) }
        catch { throw ImportError.parse(error.localizedDescription) }

        let newCases = try (payload.clinical ?? []).enumerated()
            .map { try $0.element.toModel("Clinical case #\($0.offset + 1)") }
        let newDaily = try (payload.daily ?? []).enumerated()
            .map { try $0.element.toModel("Daily case #\($0.offset + 1)") }

        let summary = ImportSummary(clinical: newCases.count, daily: newDaily.count)
        guard summary.total > 0 else { throw ImportError.nothing }

        clinicalCases.insert(contentsOf: newCases, at: 0)
        dailyCases.insert(contentsOf: newDaily, at: 0)
        save()
        return summary
    }

    // MARK: Persistence
    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return }
        clinicalCases = payload.clinical
        dailyCases = payload.daily
        mcqs = payload.mcqs ?? []
    }

    private func save() {
        let payload = Payload(clinical: clinicalCases, daily: dailyCases, mcqs: mcqs)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
