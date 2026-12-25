import Foundation

/// A simulator case's lecture video: a link that works for a few hours.
struct CaseVideo: Equatable {
    let url: URL
    let seconds: Int?
    /// The moment shown as the still picture before Play: the page with the patient's details.
    let poster: Double

    /// Every lecture opens on an empty page; by this moment its patient is on screen.
    static let usualPoster = 9.0

    init(url: URL, seconds: Int?, poster: Double? = nil) {
        self.url = url; self.seconds = seconds
        self.poster = poster.flatMap { $0 >= 0 ? $0 : nil } ?? Self.usualPoster
    }

    init?(_ d: [String: Any]?) {
        guard let d, let url = (d["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        self.init(url: url, seconds: (d["duration_seconds"] as? NSNumber)?.intValue,
                  poster: (d["poster_seconds"] as? NSNumber)?.doubleValue)
    }
}

// The `case-video` Edge Function (supabase/functions/case-video).
extension SupabaseService {
    private static let caseVideoFunction = "case-video"

    /// Player: the lecture of a case they have finished. `.success(nil)` = it has none.
    func caseLecture(caseId: String) async -> Result<CaseVideo?, SBError> {
        let r = await simFunction(Self.caseVideoFunction, ["action": "play", "case_id": caseId], timeout: 20)
        guard let obj = r.obj else { return .failure(.badRequest(r.error ?? "Couldn't load the video.")) }
        return .success(CaseVideo(obj["video"] as? [String: Any]))
    }

    // MARK: Admin

    struct CaseVideoInfo { let bytes: Int64; let seconds: Int? }

    /// Which simulator cases have a lecture video (case id → its size and length).
    func caseVideosAdmin() async throws -> [String: CaseVideoInfo] {
        let (data, _) = try await send(method: "GET", path: "rest/v1/simulator_case_videos?select=case_id,bytes,duration_seconds", admin: true)
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw SBError.badJSON }
        return Dictionary(rows.compactMap { r in
            (r["case_id"] as? String).map { ($0, CaseVideoInfo(bytes: (r["bytes"] as? NSNumber)?.int64Value ?? 0,
                                                               seconds: (r["duration_seconds"] as? NSNumber)?.intValue)) }
        }, uniquingKeysWith: { a, _ in a })
    }

    func caseVideoUploadLink(caseId: String, bytes: Int64) async throws -> (url: URL, key: String) {
        let o = try await caseVideoAdmin("upload", caseId, ["bytes": bytes])
        guard let url = (o["url"] as? String).flatMap(URL.init(string:)), let key = o["key"] as? String else { throw SBError.badJSON }
        return (url, key)
    }

    func saveCaseVideo(caseId: String, key: String, seconds: Int) async throws {
        _ = try await caseVideoAdmin("save", caseId, ["key": key, "duration_seconds": seconds])
    }

    func removeCaseVideo(caseId: String) async throws { _ = try await caseVideoAdmin("remove", caseId) }

    func previewCaseVideo(caseId: String) async throws -> CaseVideo? {
        CaseVideo(try await caseVideoAdmin("preview", caseId)["video"] as? [String: Any])
    }

    private func caseVideoAdmin(_ action: String, _ caseId: String, _ extra: [String: Any] = [:]) async throws -> [String: Any] {
        guard isConfigured else { throw SBError.notConfigured }
        guard isAdminSignedIn else { throw SBError.notSignedIn }
        let body = try JSONSerialization.data(withJSONObject: ["action": action, "case_id": caseId].merging(extra) { a, _ in a })
        do {
            let (data, _) = try await send(method: "POST", path: "functions/v1/\(Self.caseVideoFunction)", body: body, admin: true, timeout: 60)
            guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SBError.badJSON }
            return o
        } catch let SBError.http(code, message) {
            let own = ((try? JSONSerialization.jsonObject(with: Data(message.utf8))) as? [String: Any])?["error"] as? String
            throw SBError.badRequest(own ?? (code == 404 ? "Case videos aren't switched on on the server yet." : "The video server had a problem. Try again."))
        }
    }
}
