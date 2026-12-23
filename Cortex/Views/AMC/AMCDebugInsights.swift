#if DEBUG
import Foundation

/// Verification-only Insights data (DEBUG only, never shipped).
/// CX_AMC_PROFILE = few (default: the 5 sample attempts) | many (45, improving,
/// with a brand-new domain) | mixed (12: strong diagnosis, weak history) | none.
/// CX_AMC_PLAN = ready (default) | building | pro | none — the written analysis.
extension AMCDemo {
    static var attempts: [AMCAttempt] {
        switch ProcessInfo.processInfo.environment["CX_AMC_PROFILE"] ?? "few" {
        case "many": return generated(45, improving: true)
        case "mixed": return generated(12, improving: false)
        case "none": return []
        default: return sampleAttempts
        }
    }

    static var planState: AMCPlanState {
        switch ProcessInfo.processInfo.environment["CX_AMC_PLAN"] ?? "ready" {
        case "building": return .building
        case "pro": return .proLocked
        default: return .idle
        }
    }

    /// Server-shaped attempts. i = 0 is the newest. `improving`: global and history
    /// climb from ~2 to ~5 over time; otherwise diagnosis is strong and history weak.
    private static func generated(_ n: Int, improving: Bool) -> [AMCAttempt] {
        let iso = ISO8601DateFormatter()
        let now = Date()
        let pool = stations
        return (0..<n).compactMap { i in
            let s = pool[i % pool.count]
            let age = Double(i) / Double(max(n - 1, 1))            // 0 newest … 1 oldest
            let wobble = [0, 1, -1, 0, 1, 0, -1][i % 7]
            func clamp(_ x: Double) -> Int { max(1, min(7, Int(x.rounded()))) }
            let hx = improving ? clamp(5.2 - 3 * age + Double(wobble) * 0.6) : clamp(2.6 + Double(wobble) * 0.5)
            let dx = improving ? clamp(4.5 - 1.5 * age) : clamp(5.8 + Double(wobble) * 0.4)
            let ap = clamp(4.6 + Double(wobble) * 0.5)
            var sheet: [(String, Int)] = [("approach", ap), ("history", hx)]
            if improving && i % 6 == 0 { sheet.append(("handover", clamp(3.5 + Double(wobble)))) }   // a brand-new domain
            if i % 5 == 0 { sheet.append(("time_management", 3)) }   // never shown
            if s.focus == .diagnostic || i % 2 == 0 { sheet.append(("diagnosis", i % 9 == 4 ? 0 : dx)) }
            if s.focus == .management { sheet.append(("management", clamp(3.8 + Double(wobble) * 0.5))) }
            let g = max(1, min(7, (hx + dx + 1) / 2 - (improving && age > 0.6 ? 1 : 0)))
            var steps: [[String: Any]] = [["text": "Introduces self and checks identity", "domain": "approach", "observed": true, "evidence": ""]]
            if hx <= 3 { steps.append(["text": "Asks about current medications", "domain": "history", "observed": false, "evidence": ""]) }
            if hx <= 2 { steps.append(["text": "Screens for red flags", "domain": "history", "observed": false, "evidence": ""]) }
            let domains = sheet.map { ["key": $0.0, "name": $0.0 == "handover" ? "Clinical handover" : $0.0 == "time_management" ? "Time management" : AMCDomains.name($0.0),
                                       "score": $0.1, "reason": $0.1 >= 4 ? "Adequate." : "Missed key parts.",
                                       "evidence": [String]()] as [String: Any] }
            let ended = now.addingTimeInterval(-Double(i) * 86_400 - 3_600)
            return AMCAttempt(["id": "demo-gen-\(i)", "station_id": s.id, "status": "completed",
                               "started_at": iso.string(from: ended.addingTimeInterval(-1_200)),
                               "ended_at": iso.string(from: ended),
                               "global_rating": g, "passed": g >= 4,
                               "station_title": s.title, "discipline": s.discipline.rawValue, "main_focus": s.focus.rawValue,
                               "result": ["domains": domains, "key_steps": steps, "global_reason": "Sample.",
                                          "station": ["title": s.title]]])
        }
    }

    /// A server-shaped plan (as amc-insights stores it).
    static var learningPlan: AMCLearningPlan? {
        if ProcessInfo.processInfo.environment["CX_AMC_PLAN"].map({ ["none", "pro", "building"].contains($0) }) == true { return nil }
        return AMCLearningPlan([
            "attempts": 5, "generated_at": "2026-12-23T10:00:00.000Z",
            "domains": [
                ["key": "approach",
                 "overview": "You open well: you introduce yourself, check identity and keep the conversation patient-centred. Safety-netting is where you lose marks — you rarely tell the patient what should bring them back.",
                 "strengths": [["text": "Introduces yourself and confirms identity at the start of every station.", "stations": ["S1", "S2", "S3"]],
                               ["text": "Uses plain language and checks the patient's understanding.", "stations": ["S2", "S5"]]],
                 "improve": [["title": "Safety-netting", "detail": "You ended two stations without telling the patient what to watch for.",
                              "why": "In the AMC exam, safe discharge advice is part of patient safety and examiners expect it.",
                              "how": "Close every patient-facing task with: what to watch for, when to come back, and who to call.",
                              "stations": ["S1", "S4"]]],
                 "recurring": [["text": "No safety-netting advice before ending", "count": 2, "stations": ["S1", "S4"]]],
                 "strategy": ["Practise a fixed closing line with safety-netting for every station.",
                              "Ask \"What questions do you have?\" before you finish."],
                 "practice_topics": ["Fever in a child", "Low mood"]],
                ["key": "history",
                 "overview": "You find the presenting complaint quickly, but the history stops short: medication history and red-flag screening are often missed, which caps your score.",
                 "strengths": [["text": "Opens with a good open question and lets the patient talk.", "stations": ["S2", "S3"]]],
                 "improve": [["title": "Medication history", "detail": "Current medications weren't asked about in most of your history stations.",
                              "why": "Medicines explain symptoms, change management and reveal contraindications.",
                              "how": "Ask about prescribed, over-the-counter and herbal medicines, adherence and allergies in every history.",
                              "stations": ["S1", "S4", "S5"]],
                             ["title": "Red-flag screening", "detail": "Serious causes weren't systematically excluded.",
                              "why": "Missing a red flag is an unsafe omission and can fail the station.",
                              "how": "Before moving on, run the red flags for the presenting complaint out loud.",
                              "stations": ["S4", "S5"]]],
                 "recurring": [["text": "Medication history not asked", "count": 3, "stations": ["S1", "S4", "S5"]],
                               ["text": "Red flags not screened", "count": 2, "stations": ["S4", "S5"]]],
                 "strategy": ["Use SOCRATES for pain, then a fixed sweep: past history, medicines, allergies, family, social.",
                              "Practise medication histories in three different presentations.",
                              "Say the red flags for the complaint before moving to the next section."],
                 "practice_topics": ["Headache history", "Chest pain history", "Abdominal pain history"]],
            ],
        ])
    }
}
#endif
