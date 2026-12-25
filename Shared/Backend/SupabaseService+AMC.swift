import Foundation

// =============================================================================
// AMC exam mode — Supabase calls. Player side: stations, start, turn stream,
// marking, own attempts. Admin side: station CRUD, the Australian guideline
// library, note photos, investigation images, custom task types, generation.
// All of it is separate from the simulator's tables and functions.
// =============================================================================

extension SupabaseService {

    // MARK: Player

    /// Published AMC stations (admins also get drafts, for test-play).
    func amcStations() async -> (stations: [AMCStation]?, error: String?) {
        let r = await amcRPC("get_amc_stations", [:])
        if let data = r.data, let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return (arr.compactMap(AMCStation.init), nil)
        }
        return (nil, r.error ?? "Couldn't load AMC stations.")
    }

    /// Start an attempt. Pro only; with credits on, the same credit check as simulator cases.
    func amcStart(stationId: String, requestId: String) async -> (attemptId: String?, proRequired: Bool, error: String?) {
        let r = await amcRPC("amc_start_attempt", ["p_station": stationId, "p_request_id": requestId])
        if r.proRequired { return (nil, true, nil) }
        if let data = r.data, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let id = o["attempt_id"] as? String { return (id, false, nil) }
        return (nil, false, r.error ?? "Couldn't start the station.")
    }

    /// The player's attempts, newest first (exam-mode progress).
    func amcMyAttempts() async -> [AMCAttempt]? {
        let r = await amcRPC("get_my_amc_attempts", [:])
        guard let data = r.data, let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return arr.compactMap(AMCAttempt.init)
    }

    /// Lines recorded so far (to rebuild the transcript when resuming).
    func amcLines(attemptId: String) async -> [[String: Any]] {
        let r = await simFunction("amc-station", ["action": "lines", "attempt_id": attemptId])
        return r.obj?["lines"] as? [[String: Any]] ?? []
    }

    func amcAbandon(attemptId: String) async {
        _ = await simFunction("amc-station", ["action": "abandon", "attempt_id": attemptId])
    }

    /// Mark the attempt (idempotent). `pending` → still marking, call again shortly.
    func amcMark(attemptId: String, telemetry: [String: Any]? = nil) async -> (result: AMCResult?, pending: Bool, error: String?) {
        var body: [String: Any] = ["attempt_id": attemptId]
        if let telemetry { body["telemetry"] = telemetry }
        let r = await simFunction("amc-mark", body, timeout: 150)
        guard let o = r.obj else { return (nil, false, r.error ?? "Marking didn't finish.") }
        if o["pending"] as? Bool == true { return (nil, true, nil) }
        guard let res = o["result"] as? [String: Any] else { return (nil, false, o["error"] as? String ?? "Marking didn't finish.") }
        let avg = (o["curion_average"] as? Double) ?? (o["curion_average"] as? Int).map(Double.init)
        let result = AMCResult(res, globalRating: o["global_rating"] as? Int, passed: o["passed"] as? Bool,
                               curionAverage: avg, passMark: o["pass_mark"] as? Int ?? 4)
        return (result, false, result == nil ? "Marking didn't finish." : nil)
    }

    /// The detailed debrief for a marked attempt (Where you lost points, time &
    /// fluency, Australian clinical practice). `pending` while it's being written.
    func amcDebrief(attemptId: String) async -> (debrief: AMCDebrief?, timing: AMCTiming?, pending: Bool, error: String?) {
        let r = await simFunction("amc-mark", ["attempt_id": attemptId, "action": "debrief"], timeout: 150)
        let retry = "Something went wrong on our side. Your score above isn't affected — try again in a moment."
        guard let o = r.obj else { return (nil, nil, false, retry) }
        if o["pending"] as? Bool == true { return (nil, nil, true, nil) }
        // A server without the debrief just sends the saved result back.
        if o["debrief"] == nil, o["result"] != nil {
            return (nil, nil, false, "Detailed feedback isn't available yet. Your score above is final.")
        }
        let d = AMCDebrief(o["debrief"] as? [String: Any])
        return (d, AMCTiming(o["timing"] as? [String: Any]), false, d == nil ? retry : nil)
    }

    struct AMCInsightsReply {
        var plan: AMCLearningPlan?
        /// The plan was built from the player's latest marked stations.
        var current = false
        var pending = false
        var proRequired = false
        var outOfCredits = false
        var error: String?
    }

    /// The Insights learning plan. `build: false` reads the saved one (instant,
    /// no AI); `build: true` rebuilds it if a station was marked since (charged
    /// in credits; free when it's already current).
    func amcInsights(build: Bool) async -> AMCInsightsReply {
        let r = await simFunction("amc-insights", ["action": build ? "build" : "get"], timeout: build ? 150 : 20)
        var out = AMCInsightsReply()
        if let o = r.obj {
            out.plan = AMCLearningPlan(o["plan"] as? [String: Any])
            out.current = o["current"] as? Bool ?? false
            out.pending = o["pending"] as? Bool ?? false
            return out
        }
        switch r.error {
        case "pro_required": out.proRequired = true
        case "insufficient_credits": out.outOfCredits = true
        default: out.error = "Your learning plan didn't update. Pull down to try again."
        }
        return out
    }

    /// ElevenLabs realtime-STT token for an AMC station.
    func amcSttToken(stationId: String) async -> (token: String?, error: String?) {
        let r = await simFunction("amc-stt-token", ["station_id": stationId])
        return (r.obj?["token"] as? String, r.error)
    }

    // MARK: Admin

    struct AdminAMCStationRow: Identifiable {
        let id: String, slug: String, title: String, discipline: String, specialty: String?, focus: String
        let isPublished: Bool
        let json: String
    }
    struct AMCGuideline: Identifiable, Hashable {
        let id: String, title: String, discipline: String?
        /// A link the generator reads (nil = an uploaded PDF).
        var url: String? = nil
    }
    struct AMCCustomTaskType: Identifiable {
        let id: String, key: String, label: String
        let talksTo: AMCTalksTo, whoAnswers: AMCWhoAnswers, onScreen: AMCOnScreen
    }

    func fetchAMCStationsAdmin() async throws -> [AdminAMCStationRow] {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let (data, _) = try await send(method: "GET",
            path: "rest/v1/amc_stations?select=*&order=created_at.desc", admin: true)
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let id = row["id"] as? String, let slug = row["slug"] as? String else { return nil }
            var editable = row
            for k in ["id", "created_at", "updated_at"] { editable.removeValue(forKey: k) }
            return AdminAMCStationRow(id: id, slug: slug, title: row["title"] as? String ?? "Station",
                                      discipline: row["discipline"] as? String ?? "",
                                      specialty: row["specialty"] as? String,
                                      focus: row["main_focus"] as? String ?? "",
                                      isPublished: row["is_published"] as? Bool ?? false,
                                      json: Self.prettyJSON(editable))
        }
    }

    /// Create or update one station from its JSON (upsert on slug). The server
    /// rejects anything that isn't exactly 8 minutes of tasks.
    func upsertAMCStation(json: String) async throws {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        guard var row = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else {
            throw SBError.badRequest("The station JSON isn't valid.")
        }
        guard let slug = (row["slug"] as? String)?.trimmed, !slug.isEmpty else { throw SBError.badRequest("The station needs a slug.") }
        let tasks = (row["tasks"] as? [[String: Any]] ?? []).compactMap(AMCTask.init)
        let total = tasks.reduce(0) { $0 + $1.seconds }
        guard total == 480 else { throw SBError.badRequest("The tasks add up to \(total / 60):\(String(format: "%02d", total % 60)) — they must be exactly 8:00.") }
        for k in ["id", "created_at", "updated_at"] { row.removeValue(forKey: k) }
        // Fix the station's character (PatientAvatar): new → current cast; existing →
        // the one it already shows (computed from the SAVED row, so edits can't change it).
        var patient = row["patient"] as? [String: Any] ?? [:]
        if (patient["cast"] as? String ?? "").isEmpty {
            let old = try await existingRows(table: "amc_stations", select: "id,slug,title,patient,candidate", slugs: [slug])[slug]
            if let old {
                patient["cast"] = ((old["patient"] as? [String: Any])?["cast"] as? String) ?? PatientAvatar.amcStation(
                    title: old["title"] as? String ?? "AMC station", row: old, seed: old["id"] as? String ?? slug, pools: .frozen)
            } else {
                patient["cast"] = PatientAvatar.amcStation(
                    title: row["title"] as? String ?? "AMC station", row: row, seed: slug, pools: .current)
            }
            row["patient"] = patient
        }
        let body = try JSONSerialization.data(withJSONObject: [row])
        do {
            _ = try await send(method: "POST", path: "rest/v1/amc_stations?on_conflict=slug", body: body, admin: true,
                               extraHeaders: ["Prefer": "resolution=merge-duplicates,return=minimal"])
        } catch let SBError.http(_, msg) {
            if msg.contains("amc_only_one_free_station") { throw SBError.badRequest("Only one station can be free.") }
            if msg.contains("amc_station_must_be_8_minutes") { throw SBError.badRequest("The tasks must add up to exactly 8 minutes.") }
            throw SBError.badRequest("Couldn't save the station: \(msg.prefix(200))")
        }
    }

    func setAMCStationPublished(id: String, published: Bool) async throws {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let body = try JSONSerialization.data(withJSONObject: ["is_published": published])
        _ = try await send(method: "PATCH", path: "rest/v1/amc_stations?id=eq.\(id)", body: body,
                           admin: true, extraHeaders: ["Prefer": "return=minimal"])
    }

    func deleteAMCStation(id: String) async throws {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        _ = try await send(method: "DELETE", path: "rest/v1/amc_stations?id=eq.\(id)",
                           admin: true, extraHeaders: ["Prefer": "return=minimal"])
    }

    // Guideline library (Australian / AMC only — kept apart from the simulator's).

    func fetchAMCGuidelines() async throws -> [AMCGuideline] {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let (data, _) = try await send(method: "GET",
            path: "rest/v1/amc_guidelines?select=id,title,discipline,url&order=title.asc", admin: true)
        let rows = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return rows.compactMap { r in
            guard let id = r["id"] as? String else { return nil }
            return AMCGuideline(id: id, title: r["title"] as? String ?? "Guideline", discipline: r["discipline"] as? String,
                                url: r["url"] as? String)
        }
    }

    /// Upload a guideline PDF to the PRIVATE amc-guidelines bucket and add it to the library.
    func uploadAMCGuideline(_ data: Data, title: String, discipline: String?) async throws {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let path = "\(UUID().uuidString.lowercased()).pdf"
        _ = try await send(method: "POST", path: "storage/v1/object/amc-guidelines/\(path)", body: data, admin: true,
                           extraHeaders: ["Content-Type": "application/pdf", "x-upsert": "true"], timeout: 180)
        var row: [String: Any] = ["title": title, "storage_path": path, "bytes": data.count]
        if let discipline, !discipline.isEmpty { row["discipline"] = discipline }
        _ = try await send(method: "POST", path: "rest/v1/amc_guidelines", body: try JSONSerialization.data(withJSONObject: row),
                           admin: true, extraHeaders: ["Prefer": "return=minimal"])
    }

    /// Add a guideline link to the library (the admin only adds links the AI can open).
    func addAMCGuidelineLink(_ url: String, title: String, discipline: String?) async throws {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        var row: [String: Any] = ["title": title, "url": url]
        if let discipline, !discipline.isEmpty { row["discipline"] = discipline }
        _ = try await send(method: "POST", path: "rest/v1/amc_guidelines", body: try JSONSerialization.data(withJSONObject: row),
                           admin: true, extraHeaders: ["Prefer": "return=minimal"])
    }

    func deleteAMCGuideline(id: String) async throws {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        _ = try await send(method: "DELETE", path: "rest/v1/amc_guidelines?id=eq.\(id)",
                           admin: true, extraHeaders: ["Prefer": "return=minimal"])
    }

    /// Upload a photo of the admin's notes to the PRIVATE amc-notes bucket; returns its path.
    func uploadAMCNote(_ data: Data, fileExtension: String = "jpg") async throws -> String {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let path = "\(UUID().uuidString.lowercased()).\(fileExtension)"
        let mime = fileExtension.lowercased() == "png" ? "image/png" : (fileExtension.lowercased() == "pdf" ? "application/pdf" : "image/jpeg")
        _ = try await send(method: "POST", path: "storage/v1/object/amc-notes/\(path)", body: data, admin: true,
                           extraHeaders: ["Content-Type": mime, "x-upsert": "true"], timeout: 120)
        return path
    }

    /// Upload the real investigation image (X-ray / ECG / bloods) for a task; returns its public URL.
    func uploadAMCStationImage(_ data: Data, fileExtension: String = "jpg") async throws -> String {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let name = "\(UUID().uuidString.lowercased()).\(fileExtension)"
        let mime = fileExtension.lowercased() == "png" ? "image/png" : "image/jpeg"
        _ = try await send(method: "POST", path: "storage/v1/object/amc-station-images/\(name)", body: data, admin: true,
                           extraHeaders: ["Content-Type": mime, "x-upsert": "true"], timeout: 120)
        return "\(SupabaseConfig.url)/storage/v1/object/public/amc-station-images/\(name)"
    }

    func fetchAMCTaskTypes() async throws -> [AMCCustomTaskType] {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let (data, _) = try await send(method: "GET", path: "rest/v1/amc_task_types?select=*&order=created_at.asc", admin: true)
        let rows = (try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return rows.compactMap { r in
            guard let id = r["id"] as? String, let key = r["key"] as? String else { return nil }
            return AMCCustomTaskType(id: id, key: key, label: r["label"] as? String ?? key,
                                     talksTo: AMCTalksTo(rawValue: r["talks_to"] as? String ?? "") ?? .examiner,
                                     whoAnswers: AMCWhoAnswers(rawValue: r["who_answers"] as? String ?? "") ?? .nobody,
                                     onScreen: AMCOnScreen(rawValue: r["on_screen"] as? String ?? "") ?? .examiner)
        }
    }

    func addAMCTaskType(label: String, talksTo: AMCTalksTo, whoAnswers: AMCWhoAnswers, onScreen: AMCOnScreen) async throws {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let key = "custom_" + label.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: "_").prefix(40)
        let row: [String: Any] = ["key": key, "label": label, "talks_to": talksTo.rawValue,
                                  "who_answers": whoAnswers.rawValue, "on_screen": onScreen.rawValue]
        _ = try await send(method: "POST", path: "rest/v1/amc_task_types?on_conflict=key",
                           body: try JSONSerialization.data(withJSONObject: [row]), admin: true,
                           extraHeaders: ["Prefer": "resolution=merge-duplicates,return=minimal"])
    }

    /// Generate a station draft with Gemini from the scenario, note photos and
    /// picked AU guidelines. Returns pretty JSON for review — never saved here.
    func generateAMCStation(scenario: String, discipline: String, specialty: String, focus: String, tasks: [AMCTask],
                            notePaths: [String], guidelineIds: [String], slug: String?) async throws -> String {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        var args: [String: Any] = ["scenario": scenario, "discipline": discipline, "main_focus": focus,
                                   "tasks": tasks.map(\.dict), "note_paths": notePaths, "guideline_ids": guidelineIds]
        if let slug, !slug.isEmpty { args["slug"] = slug }
        do {
            let (data, _) = try await send(method: "POST", path: "functions/v1/amc-author",
                                           body: try JSONSerialization.data(withJSONObject: args), admin: true, timeout: 150)
            guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var st = o["station"] as? [String: Any] else { throw SBError.badRequest("The server didn't return a station.") }
            // The candidate reads the admin's scenario word for word in reading time —
            // not the generator's rewrite of it. (The generator still uses it for everything else.)
            var cand = st["candidate"] as? [String: Any] ?? [:]
            cand["stem"] = scenario.trimmingCharacters(in: .whitespacesAndNewlines)
            cand["setting"] = ""
            st["candidate"] = cand
            st["specialty"] = specialty   // the bucket players find it in
            return Self.prettyJSON(st)
        } catch let SBError.http(_, msg) {
            if let d = msg.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let e = o["error"] as? String { throw SBError.badRequest(e) }
            throw SBError.badRequest("The station generator had a problem. Please try again.")
        }
    }

    /// What the generator read from the first note photo (the question page).
    struct AMCStemDraft {
        var scenario: String
        var discipline: AMCDiscipline?
        var focus: AMCFocus?
        var tasks: [AMCTask]
        var notes: [String]
    }

    /// Reads the FIRST note photo and returns the scenario, the tasks in order and
    /// their times (History 4 min, other tasks 2 min unless the page says) — to fill
    /// the station builder. Nothing is saved.
    func readAMCStem(notePath: String, customTypes: [AMCCustomTaskType]) async throws -> AMCStemDraft {
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let args: [String: Any] = ["action": "read_stem", "note_path": notePath,
                                   "task_types": customTypes.map { ["key": $0.key, "label": $0.label] }]
        do {
            let (data, _) = try await send(method: "POST", path: "functions/v1/amc-author",
                                           body: try JSONSerialization.data(withJSONObject: args), admin: true, timeout: 90)
            guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw SBError.badRequest("The server didn't return the case.")
            }
            var seen: [String: Int] = [:]
            let tasks: [AMCTask] = ((o["tasks"] as? [[String: Any]]) ?? []).compactMap { t in
                let type = t["type"] as? String ?? ""
                let secs = (t["seconds"] as? NSNumber)?.intValue ?? 120
                let instr = t["instruction"] as? String ?? ""
                var task: AMCTask
                if let b = AMCTask.builtIns.first(where: { $0.type == type }) {
                    task = b
                } else if let c = customTypes.first(where: { $0.key == type }) {
                    task = AMCTask(key: c.key, type: c.key, label: c.label, seconds: 120,
                                   talksTo: c.talksTo, whoAnswers: c.whoAnswers, onScreen: c.onScreen)
                } else { return nil }
                let n = seen[type, default: 0]; seen[type] = n + 1
                task.key = n == 0 ? type : "\(type)_\(n + 1)"
                task.seconds = secs
                if !instr.isEmpty { task.instruction = instr }
                // Follow the page: "tell the examiner…" / "explain to the patient…".
                if type != "ask_examiner", type != "explain_investigation",
                   let who = AMCTask.audience(in: instr), who != task.talksTo {
                    let keep = task.instruction
                    task.setAudience(who)
                    task.instruction = keep
                }
                return task
            }
            return AMCStemDraft(scenario: o["scenario"] as? String ?? "",
                                discipline: (o["discipline"] as? String).flatMap(AMCDiscipline.init(rawValue:)),
                                focus: (o["main_focus"] as? String).flatMap(AMCFocus.init(rawValue:)),
                                tasks: tasks, notes: o["notes"] as? [String] ?? [])
        } catch let SBError.http(_, msg) {
            if let d = msg.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let e = o["error"] as? String { throw SBError.badRequest(e) }
            throw SBError.badRequest("Couldn't read the first photo. Please try again.")
        }
    }

    static func prettyJSON(_ obj: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
