import Foundation

// =============================================================================
// Make Your Own Cases — Supabase calls (player). The writing itself happens on
// the server (functions/v1/user-case); the Studio library key never reaches the app.
// =============================================================================

extension SupabaseService {

    /// The player's cases, newest first (never includes the diagnosis).
    func myUserCases() async -> (items: [UserCaseItem]?, error: String?) {
        let r = await amcRPC("get_my_user_cases", [:])
        if let data = r.data, let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            return (arr.compactMap(UserCaseItem.init), nil)
        }
        return (nil, r.error ?? "Couldn't load your cases.")
    }

    func deleteUserCase(_ id: String) async -> Bool {
        let r = await amcRPC("delete_user_case", ["p_id": id])
        guard let data = r.data, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return o["deleted"] as? Bool ?? false
    }

    /// Upload a guideline PDF into the player's own folder. The server deletes it
    /// as soon as the case is written (or fails). Returns its path.
    func uploadUserCasePDF(_ data: Data) async -> String? {
        guard let uid = await currentUserId() else { return nil }
        let name = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24)
        let path = "\(uid.lowercased())/\(name).pdf"
        do {
            _ = try await send(method: "POST", path: "storage/v1/object/user-case-pdfs/\(path)", body: data, player: true,
                               extraHeaders: ["Content-Type": "application/pdf"], timeout: 90)
            return path
        } catch { return nil }
    }

    /// Ask the server to write a case. Quick checks (Pro, credits, spelling, PDF)
    /// answer at once; the case itself is written in the background.
    func startUserCase(_ req: MakeCaseRequest, pdfPath: String?, confirmed: Bool) async -> MakeCaseStart {
        guard isConfigured, isSignedIn else { return .failed("Please sign in.") }
        var args: [String: Any] = [
            "mode": "auto", "topic": req.trimmedTopic, "difficulty": req.level.rawValue,
            "language": req.language.rawValue, "minutes": req.minutes, "confirmed": confirmed,
        ]
        if let pdfPath { args["pdf_path"] = pdfPath; args["pdf_name"] = req.pdf?.name }
        let body = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("{}".utf8)
        do {
            let (data, _) = try await send(method: "POST", path: "functions/v1/user-case", body: body, player: true, timeout: 75)
            let o = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            if let s = o["suggestion"] as? String, !s.isEmpty { return .suggestion(s) }
            if let id = o["job_id"] as? String { return .started(jobId: id) }
            return .failed("Dr. Vix couldn't start this one. Please try again.")
        } catch let SBError.http(code, msg) {
            let o = msg.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let err = o["error"] as? String ?? ""
            // Only our own messages: Supabase's ("Requested function was not found") mean nothing to a player.
            let message = err.isEmpty ? nil : o["message"] as? String
            if code == 402 || err == "insufficient_credits" { noteInsufficientCredits(); return .noCredits }
            if code == 403 || err == "pro_required" { return .proRequired }
            if code == 409 { return .busy(jobId: o["job_id"] as? String, message: message ?? "Dr. Vix is still writing your last case.") }
            if err == "not_enough_info" { return .notEnoughInfo(message ?? "There isn't enough information on this topic. Please upload a guideline PDF.") }
            return .failed(message ?? "Dr. Vix couldn't start this one. Please try again — you haven't been charged.")
        } catch {
            return .failed("Couldn't reach the server. Check your connection.")
        }
    }
}
