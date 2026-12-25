#if DEBUG
import SwiftUI

/// Verification-only sample data for the AMC screens (CX_SCREEN=amc_*). Not real
/// exam content and never shipped (DEBUG only).
enum AMCDemo {
    /// Local walkthrough without the AMC backend: launch with CX_AMC_DEMO=1 (plus
    /// CX_EXAM_MODE=1). Sample stations/attempts, canned replies, sample marking.
    static var on: Bool { ProcessInfo.processInfo.environment["CX_AMC_DEMO"] != nil }
    /// CX_AMC_GATING=1: apply the real Pro / free-station rules in the demo (the
    /// first sample station is the free one); otherwise everything is unlocked.
    static var gating: Bool { ProcessInfo.processInfo.environment["CX_AMC_GATING"] != nil }

    private static func t(_ i: Int, _ secs: Int = 120) -> [String: Any] {
        AMCTask.builtIns[i].dict.merging(["seconds": secs]) { $1 }
    }
    private static func st(_ id: String, _ title: String, _ disc: String, _ focus: String,
                           _ tasks: [[String: Any]], _ setting: String, _ stem: String,
                           _ name: String, _ age: Int, _ sex: String) -> AMCStation? {
        AMCStation(["id": id, "slug": id, "title": title, "discipline": disc, "specialty": specialties[id] ?? "", "main_focus": focus,
                    "reading_seconds": 120, "is_published": true, "tasks": tasks,
                    "candidate": ["setting": setting, "stem": stem],
                    "patient": ["name": name, "age": age, "sex": sex]])
    }

    private static let specialties = [
        "demo-chest": "Cardiology", "demo-rif": "General Surgery", "demo-lump": "Breast Surgery", "demo-preg": "Early Pregnancy",
        "demo-contra": "Contraception", "demo-fever": "Infectious Diseases", "demo-wheeze": "Respiratory Medicine",
        "demo-mood": "Mood Disorders", "demo-sleep": "Mood Disorders",
    ]

    static var stations: [AMCStation] {
        [
            station,
            st("demo-chest", "Chest pain on exertion", "medicine", "diagnostic_formulation",
               [t(0), t(1), t(3), t(4)], "Emergency department",
               "Mr Lee, 58, has had central chest tightness when walking uphill for two weeks.", "Daniel Lee", 58, "male"),
            st("demo-rif", "Right iliac fossa pain", "surgery", "examination",
               [t(0), t(2, 240), t(4)], "Emergency department",
               "Jess, 22, has had abdominal pain since last night.", "Jess", 22, "female"),
            st("demo-lump", "Breast lump", "surgery", "management_counselling",
               [t(0), t(5, 240), t(4)], "General practice",
               "Mrs Patel, 46, found a lump in her left breast last week.", "Asha Patel", 46, "female"),
            st("demo-preg", "Bleeding in early pregnancy", "womens_health", "history_taking",
               [t(0, 240), t(1), t(4)], "General practice",
               "Emma, 29, is 8 weeks pregnant and has had some spotting today.", "Emma", 29, "female"),
            st("demo-contra", "Contraception counselling", "womens_health", "management_counselling",
               [t(0), t(5, 360)], "General practice",
               "Mia, 19, would like to talk about contraception.", "Mia", 19, "female"),
            st("demo-fever", "Fever in a 2-year-old", "paediatrics", "history_taking",
               [t(0, 240), t(1), t(5)], "General practice",
               "You are seeing Noah's mother. Noah, 2, has had a fever for two days.", "Noah", 2, "male"),
            st("demo-wheeze", "Wheezy 6-year-old", "paediatrics", "management_counselling",
               [t(0), t(4), t(5, 240)], "Emergency department",
               "Olivia, 6, has been wheezy since yesterday evening.", "Olivia", 6, "female"),
            st("demo-mood", "Low mood after a job loss", "mental_health", "history_taking",
               [t(0, 240), t(4), t(5)], "General practice",
               "Mr Brown, 41, says he has not been himself for a month.", "Tom Brown", 41, "male"),
            st("demo-sleep", "Not sleeping and racing thoughts", "mental_health", "diagnostic_formulation",
               [t(0, 240), t(4, 240)], "Emergency department",
               "Sophie, 27, was brought in by her partner after three nights without sleep.", "Sophie", 27, "female"),
        ].compactMap { $0 }
    }

    /// A few marked attempts so Me ▸ Insights and the station rows have data.
    static var sampleAttempts: [AMCAttempt] {
        let now = Date()
        let iso = ISO8601DateFormatter()
        func a(_ i: Int, _ sid: String, _ title: String, _ disc: String, _ focus: String,
               _ g: Int, _ scores: [String: Int], _ missed: [String], daysAgo: Int) -> AMCAttempt? {
            let domains = scores.map { ["key": $0.key, "name": AMCDomains.name($0.key), "score": $0.value,
                                        "reason": $0.value >= 4 ? "Adequate." : "Missed key parts.", "evidence": [String]()] as [String: Any] }
            let steps = missed.map { ["text": $0, "observed": false, "evidence": ""] as [String: Any] }
                + [["text": "Introduces self and checks identity", "observed": true, "evidence": "Hi, I'm one of the doctors"]]
            return AMCAttempt(["id": "demo-att-\(i)", "station_id": sid, "status": "completed",
                               "started_at": iso.string(from: now.addingTimeInterval(Double(-daysAgo) * 86_400)),
                               "global_rating": g, "passed": g >= 4,
                               "station_title": title, "discipline": disc, "main_focus": focus,
                               "result": ["domains": domains, "key_steps": steps,
                                          "global_reason": g >= 4 ? "Safe and organised." : "Key steps missed.",
                                          "summary": "Sample attempt.",
                                          "mistakes": [["quote": "Any problems down there?", "issue": "Vague wording.",
                                                        "better": "Ask directly and explain why you are asking."]]]])
        }
        return [
            a(1, "demo-station", "Tiredness in a 34-year-old", "medicine", "history_taking", 3,
              ["approach": 5, "history": 3, "diagnosis": 4], ["Asks about menstrual blood loss"], daysAgo: 1),
            a(2, "demo-chest", "Chest pain on exertion", "medicine", "diagnostic_formulation", 5,
              ["approach": 5, "history": 5, "investigations_interpretation": 4, "diagnosis": 5], [], daysAgo: 2),
            a(3, "demo-rif", "Right iliac fossa pain", "surgery", "examination", 4,
              ["approach": 4, "history": 4, "exam_choice": 4, "diagnosis": 4], ["Checks for rebound tenderness"], daysAgo: 3),
            a(4, "demo-fever", "Fever in a 2-year-old", "paediatrics", "history_taking", 2,
              ["approach": 3, "history": 2, "management": 3], ["Asks about immunisations", "Asks about fluid intake and wet nappies"], daysAgo: 4),
            a(5, "demo-mood", "Low mood after a job loss", "mental_health", "history_taking", 3,
              ["approach": 5, "history": 3, "diagnosis": 3, "management": 3], ["Asks directly about suicidal thoughts", "Asks about fluid intake and wet nappies"], daysAgo: 6),
        ].compactMap { $0 }
    }

    /// Canned replies for typed turns in the demo (the real ones come from the server).
    static func reply(task: AMCTask, text: String) -> (AMCLine.Speaker, String)? {
        let q = text.lowercased()
        switch task.whoAnswers {
        case .nobody: return nil
        case .examiner:
            if q.contains("pulse") || q.contains("vital") || q.contains("obs") {
                return (.examiner, "Pulse 92 regular, BP 118/76, temperature 36.8, sats 98% on air.")
            }
            if q.contains("conjunctiv") || q.contains("pallor") { return (.examiner, "There is conjunctival pallor.") }
            return (.examiner, "Please be specific about what you would like to examine.")
        default:
            if q.contains("period") || q.contains("bleed") { return (.patient, "They've been really heavy this year, actually.") }
            if q.contains("eat") || q.contains("diet") { return (.patient, "I stopped eating red meat a while ago.") }
            if q.contains("mood") || q.contains("sleep") { return (.patient, "I sleep fine. I'm just exhausted.") }
            return (.patient, "I'm not sure, doctor. I just feel tired all the time.")
        }
    }
    /// CX_AMC_LONG=1: a long admin-typed scenario, to check the candidate card scrolls.
    private static let longStem = """
    You are a junior medical officer in a general practice clinic in Melbourne, Australia.

    Ms Sarah Williams, a 30-year-old marketing coordinator, presents with recurrent headaches over the past six months that have recently become more bothersome and started impacting her work. She describes them as a band around her head, worse towards the end of the working day, and she has been taking paracetamol most days.

    She has recently changed roles and spends long hours at a screen. She sleeps about five hours a night and drinks four or five coffees a day. She has no significant past medical history, takes the combined oral contraceptive pill, and has no known drug allergies.

    She appears comfortable at rest and is haemodynamically stable. Her blood pressure is 124/78 mmHg, pulse 72 bpm, temperature 36.7 °C.

    Your tasks are listed below. You will be told when each task's time is up.
    """

    static var station: AMCStation {
        AMCStation([
            "id": "demo-station", "slug": "demo", "title": "Tiredness in a 34-year-old",
            "discipline": "medicine", "specialty": "Haematology", "main_focus": "history_taking", "reading_seconds": 120,
            "is_published": false, "is_free": gating,
            "tasks": [
                AMCTask.builtIns[0].dict.merging(["seconds": 240]) { $1 },
                AMCTask.builtIns[1].dict,
                AMCTask.builtIns[4].dict,
            ],
            "candidate": ["setting": ProcessInfo.processInfo.environment["CX_AMC_LONG"] != nil ? "" : "General practice",
                          "stem": ProcessInfo.processInfo.environment["CX_AMC_LONG"] != nil ? longStem
                                  : "Your next patient is Sam, 34, who has felt tired for three months.",
                          "tasks": ["Take a focused history", "Ask the examiner for findings", "Give your diagnosis"]],
            "patient": ["name": "Sam", "age": 34, "sex": "female"],
        ])!
    }

    static var result: AMCResult { debriefResult(debriefKind) }

    /// The original plain sample (no debrief).
    static var plainResult: AMCResult {
        AMCResult([
            "domains": [
                ["key": "approach", "name": "Approach to patient", "score": 5, "reason": "Introduced self, open question, empathic.", "evidence": []],
                ["key": "history", "name": "History taking", "score": 3, "reason": "Missed menstrual and dietary history.", "evidence": []],
                ["key": "diagnosis", "name": "Diagnosis / differentials", "score": 4, "reason": "Likely diagnosis given with two differentials.", "evidence": []],
            ],
            "key_steps": [
                ["text": "Asks about menstrual blood loss", "observed": false, "evidence": ""],
                ["text": "Screens for low mood", "observed": true, "evidence": "How has your mood been?"],
            ],
            "mistakes": [["quote": "Any problems down there?", "issue": "Vague question; the examiner noted unclear wording.", "better": "Ask directly: “How heavy are your periods?”"]],
            "global_reason": "Approach good, but a key history step was missed.",
            "ideal_answer": ["Open question, then fatigue characterisation", "Menstrual, diet, mood, sleep, red flags"],
            "summary": "A solid start, but the history missed a key cause.",
            "station": ["title": "Tiredness in a 34-year-old", "main_focus": "history_taking", "discipline": "medicine"],
        ], globalRating: 3, passed: false, curionAverage: 3.6)!
    }

    @MainActor static func session(phase: AMCSession.Phase) -> AMCSession {
        let s = AMCSession(station: station, attemptId: "demo",
                           store: AMCStore(),
                           resumeFrom: AMCInProgress(attemptId: "demo", stationId: "demo-station", title: "",
                                                     reading: phase == .reading,
                                                     taskIndex: Int(ProcessInfo.processInfo.environment["CX_AMC_TASK"] ?? "") ?? 0,
                                                     remaining: 95),
                           typingOnly: ProcessInfo.processInfo.environment["CX_AMC_TYPING"] != nil)
        s.resumeClock()   // runs the clock, as when a player resumes
        // CX_AMC_LAGTEST=1: ask one typed question after 2 s and log the clock to
        // the millisecond, to prove the wait for the answer isn't charged.
        if ProcessInfo.processInfo.environment["CX_AMC_LAGTEST"] != nil {
            Task { @MainActor in
                let t0 = AMCSession.now
                try? await Task.sleep(for: .seconds(2))
                Task { await s.say("What is the blood pressure?", typed: true) }
                for _ in 0..<40 {
                    NSLog("%@", String(format: "⏱ t=%6.3f used=%7.3f shown=%d held=%@",
                                 AMCSession.now - t0, s.clockElapsed, s.remaining, s.waitingForReply ? "yes" : "no"))
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
        if phase == .task {
            s.lines = [AMCLine(speaker: .candidate, text: "Hi Sam, I'm one of the doctors. What brings you in today?", taskIndex: 0),
                       AMCLine(speaker: .patient, text: "I've just been so tired lately, doctor.", taskIndex: 0)]
        }
        return s
    }
}
#endif
