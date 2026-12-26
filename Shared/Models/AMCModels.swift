import Foundation

// =============================================================================
// AMC exam mode — client models. Stations carry only the SAFE fields the server
// ships (get_amc_stations): never the patient script, examiner findings or mark
// sheet. Progress (attempts + results) lives server-side in amc_attempts, kept
// apart from normal-mode progress.
// =============================================================================

/// The exam-mode setting, synced with the account (profile key `examMode`).
struct ExamModeState: Codable, Equatable {
    var on = false
    /// "AMC Clinical" is the only exam for now.
    var exam = ExamModeState.amc
    /// "YYYY-MM" of the planned exam, if the player gave one.
    var month: String? = nil

    static let amc = "AMC Clinical"
    /// Exams shown in the picker; only AMC is available today.
    static let exams: [(name: String, available: Bool)] = [(amc, true), ("PLAB 2", false)]

    var isAMC: Bool { on && exam == Self.amc }

    init(on: Bool = false, exam: String = ExamModeState.amc, month: String? = nil) {
        self.on = on; self.exam = exam; self.month = month
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        on = (try? c.decodeIfPresent(Bool.self, forKey: .on)) ?? false
        exam = (try? c.decodeIfPresent(String.self, forKey: .exam)) ?? Self.amc
        month = (try? c.decodeIfPresent(String.self, forKey: .month)) ?? nil
    }

    /// Whole weeks until the exam month starts (nil when unknown or past).
    var weeksToExam: Int? {
        guard let month, let d = Self.monthFormatter.date(from: month) else { return nil }
        let days = Calendar.current.dateComponents([.day], from: Date(), to: d).day ?? -1
        return days < 0 ? nil : days / 7
    }
    static let monthFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
}

enum AMCDiscipline: String, CaseIterable, Identifiable {
    case medicine, surgery, womensHealth = "womens_health", paediatrics, mentalHealth = "mental_health"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .medicine: "Medicine"
        case .surgery: "Surgery"
        case .womensHealth: "Women's health"
        case .paediatrics: "Paediatrics"
        case .mentalHealth: "Mental health"
        }
    }
    /// The specialty name the existing sticker art understands.
    var stickerSpecialty: String {
        switch self {
        case .medicine: "General Medicine"
        case .surgery: "Surgery"
        case .womensHealth: "Obstetrics & Gynaecology"
        case .paediatrics: "Paediatrics"
        case .mentalHealth: "Psychiatry"
        }
    }
    /// The sticker for one of its specialty buckets: the specialty's own art, or
    /// the discipline's when there is none.
    func sticker(for specialty: String) -> String {
        self == .mentalHealth || SpecialtySticker.asset(for: specialty) == "spec-medicine" ? stickerSpecialty : specialty
    }
}

/// Predominant Assessment Area (the station's main focus).
enum AMCFocus: String, CaseIterable, Identifiable {
    case history = "history_taking", examination, diagnostic = "diagnostic_formulation",
         management = "management_counselling"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .history: "History taking"
        case .examination: "Examination"
        case .diagnostic: "Diagnostic formulation"
        case .management: "Management, counselling & education"
        }
    }
}

enum AMCTalksTo: String, CaseIterable { case patient, examiner
    var label: String { self == .patient ? "Patient" : "Examiner" }
}
enum AMCWhoAnswers: String, CaseIterable { case patient, patientScripted = "patient_scripted", examiner, nobody
    var label: String {
        switch self {
        case .patient: "Patient"
        case .patientScripted: "Patient (scripted reactions only)"
        case .examiner: "Examiner (only what's asked)"
        case .nobody: "Nobody"
        }
    }
}
enum AMCOnScreen: String, CaseIterable { case patient, examiner, image
    var label: String {
        switch self { case .patient: "Patient"; case .examiner: "Examiner"; case .image: "Uploaded image" }
    }
}

struct AMCTask: Identifiable, Equatable {
    var id: String { key }
    var key: String
    var type: String
    var label: String
    var seconds: Int
    var instruction: String
    var talksTo: AMCTalksTo
    var whoAnswers: AMCWhoAnswers
    var onScreen: AMCOnScreen
    var imageURL: String?

    init(key: String, type: String, label: String, seconds: Int, instruction: String = "",
         talksTo: AMCTalksTo, whoAnswers: AMCWhoAnswers, onScreen: AMCOnScreen, imageURL: String? = nil) {
        self.key = key; self.type = type; self.label = label; self.seconds = seconds
        self.instruction = instruction; self.talksTo = talksTo; self.whoAnswers = whoAnswers
        self.onScreen = onScreen; self.imageURL = imageURL
    }

    init?(_ d: [String: Any]) {
        guard let label = d["label"] as? String else { return nil }
        key = d["key"] as? String ?? UUID().uuidString
        type = d["type"] as? String ?? "custom"
        self.label = label
        seconds = (d["seconds"] as? Int) ?? Int((d["seconds"] as? Double) ?? 60)
        instruction = d["instruction"] as? String ?? ""
        talksTo = AMCTalksTo(rawValue: d["talks_to"] as? String ?? "") ?? .examiner
        whoAnswers = AMCWhoAnswers(rawValue: d["who_answers"] as? String ?? "") ?? .nobody
        onScreen = AMCOnScreen(rawValue: d["on_screen"] as? String ?? "") ?? .examiner
        imageURL = (d["image_url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    var dict: [String: Any] {
        var d: [String: Any] = ["key": key, "type": type, "label": label, "seconds": seconds,
                                "instruction": instruction, "talks_to": talksTo.rawValue,
                                "who_answers": whoAnswers.rawValue, "on_screen": onScreen.rawValue]
        if let imageURL { d["image_url"] = imageURL }
        return d
    }

    var minutesText: String { "\(Self.minutes(seconds)) min" }
    /// "4" or "1.5": minutes without the unit.
    static func minutes(_ seconds: Int) -> String {
        seconds % 60 == 0 ? "\(seconds / 60)" : String(format: "%.1f", Double(seconds) / 60)
    }

    /// Built-in task-bar types (the admin can add more with "+").
    /// Diagnosis & differentials told to the patient: the patient only listens —
    /// on screen, but never replies (no reactions at all).
    var patientListensOnly: Bool { type == "diagnosis" && talksTo == .patient }
    /// Does anyone reply in this task?
    var getsReply: Bool { whoAnswers != .nobody && !patientListensOnly }

    /// Who the candidate speaks to in this task. To the patient → the patient is on
    /// screen and replies; to the examiner → the examiner is on screen and listens
    /// (or answers, for "ask the examiner"). An uploaded image stays on screen.
    mutating func setAudience(_ to: AMCTalksTo) {
        talksTo = to
        switch to {
        case .patient:
            if type == "diagnosis" { whoAnswers = .nobody }            // the patient just listens
            else if whoAnswers != .patientScripted { whoAnswers = .patient }
            if onScreen != .image { onScreen = .patient }
        case .examiner:
            whoAnswers = type == "ask_examiner" ? .examiner : .nobody
            if onScreen != .image { onScreen = .examiner }
        }
        // Keep the instruction's wording in step with who is listening.
        if to == .patient { instruction = instruction.replacingOccurrences(of: "the examiner", with: "the patient") }
        else { instruction = instruction.replacingOccurrences(of: "to the patient", with: "to the examiner") }
    }

    /// The audience the wording of an instruction asks for, if it names one.
    static func audience(in instruction: String) -> AMCTalksTo? {
        let s = instruction.lowercased()
        let p = s.range(of: "patient") != nil || s.range(of: "parent") != nil || s.range(of: "mother") != nil
        let e = s.range(of: "examiner") != nil
        return p == e ? nil : (p ? .patient : .examiner)
    }

    static let builtIns: [AMCTask] = [
        AMCTask(key: "history", type: "history", label: "History", seconds: 120,
                instruction: "Take a focused history from the patient.", talksTo: .patient, whoAnswers: .patient, onScreen: .patient),
        AMCTask(key: "ask_examiner", type: "ask_examiner", label: "Ask examiner (physical examination)", seconds: 120,
                instruction: "Ask the examiner for the relevant examination findings.", talksTo: .examiner, whoAnswers: .examiner, onScreen: .examiner),
        AMCTask(key: "describe_exam", type: "describe_exam", label: "Describe the examination", seconds: 120,
                instruction: "Tell the examiner which examination you would do, how, and what you would look for.", talksTo: .examiner, whoAnswers: .nobody, onScreen: .examiner),
        AMCTask(key: "explain_investigation", type: "explain_investigation", label: "Explain investigation", seconds: 120,
                instruction: "Explain the investigation to the examiner.", talksTo: .examiner, whoAnswers: .nobody, onScreen: .image),
        AMCTask(key: "diagnosis", type: "diagnosis", label: "Diagnosis & differentials", seconds: 120,
                instruction: "Explain your most likely diagnosis and the differentials to the patient, with your reasons.", talksTo: .patient, whoAnswers: .nobody, onScreen: .patient),
        AMCTask(key: "management", type: "management", label: "Management plan", seconds: 120,
                instruction: "Outline your management plan to the examiner.", talksTo: .examiner, whoAnswers: .nobody, onScreen: .examiner),
        AMCTask(key: "counselling", type: "counselling", label: "Counselling", seconds: 120,
                instruction: "Counsel the patient.", talksTo: .patient, whoAnswers: .patient, onScreen: .patient),
    ]
}

struct AMCStation: Identifiable {
    let id: String
    let slug: String
    let title: String
    let discipline: AMCDiscipline
    /// The bucket it sits in inside its discipline, e.g. "Cardiology" (AMCSpecialties).
    let specialty: String
    let focus: AMCFocus
    let readingSeconds: Int
    let tasks: [AMCTask]
    let setting: String
    let stem: String
    let taskLines: [String]
    let patientName: String
    let patientAge: Int
    let patientSex: String
    /// The station's fixed character (`patient.cast`), stored when it was saved.
    let cast: String?
    let isPublished: Bool
    /// The one AMC station a free player may open (their one free case in the app).
    let isFree: Bool
    /// Keys of the domains this station's mark sheet scores (e.g. approach,
    /// history, diagnosis), when the server sends them; see `markedDomains`.
    let markSheetDomains: [String]

    init?(_ d: [String: Any]) {
        guard let id = d["id"] as? String else { return nil }
        self.id = id
        slug = d["slug"] as? String ?? ""
        title = d["title"] as? String ?? "AMC station"
        discipline = AMCDiscipline(rawValue: d["discipline"] as? String ?? "") ?? .medicine
        specialty = AMCSpecialties.bucket(d["specialty"] as? String, in: discipline.rawValue)
        focus = AMCFocus(rawValue: d["main_focus"] as? String ?? "") ?? .history
        readingSeconds = d["reading_seconds"] as? Int ?? 120
        tasks = (d["tasks"] as? [[String: Any]] ?? []).compactMap(AMCTask.init)
        let c = d["candidate"] as? [String: Any] ?? [:]
        setting = c["setting"] as? String ?? ""
        stem = c["stem"] as? String ?? ""
        taskLines = (c["tasks"] as? [String]) ?? tasks.map { "\($0.instruction.isEmpty ? $0.label : $0.instruction) (\($0.minutesText))" }
        let p = d["patient"] as? [String: Any] ?? [:]
        patientName = p["name"] as? String ?? "Patient"
        patientAge = (p["age"] as? Int) ?? Int((p["age"] as? Double) ?? 0)
        patientSex = (p["sex"] as? String ?? "").capitalized
        cast = p["cast"] as? String
        isPublished = d["is_published"] as? Bool ?? true
        isFree = d["is_free"] as? Bool ?? false
        let fromList = (d["domains"] as? [Any] ?? []).compactMap { ($0 as? String) ?? ($0 as? [String: Any])?["key"] as? String }
        let fromSheet = ((d["marking"] as? [String: Any])?["domains"] as? [[String: Any]] ?? []).compactMap { $0["key"] as? String }
        markSheetDomains = fromList.isEmpty ? fromSheet : fromList
    }

    /// The domains this station is marked on, in mark-sheet order. Uses the mark
    /// sheet when the server sends it; otherwise works them out from the parts
    /// (every station marks the approach to the patient, then one or more
    /// domains per part — the same rule the station author follows).
    var markedDomains: [String] {
        if !markSheetDomains.isEmpty { return markSheetDomains }
        var keys = ["approach"]
        for t in tasks {
            let add: [String]
            switch t.type {
            case "history": add = ["history"]
            case "ask_examiner": add = ["exam_choice"]
            case "describe_exam": add = ["exam_choice", "commentary"]
            case "explain_investigation": add = ["investigations_interpretation"]
            case "diagnosis": add = ["diagnosis"]
            case "management": add = ["management"]
            case "counselling": add = ["counselling"]
            default: add = []
            }
            for k in add where !keys.contains(k) { keys.append(k) }
        }
        return keys
    }

    /// The animated character for the patient (same cast as the simulator).
    var avatarName: String {
        PatientAvatar.resolve(stored: cast, age: patientAge, sex: patientSex, text: stem + " " + title, seed: id)
    }
    var totalSeconds: Int { tasks.reduce(0) { $0 + $1.seconds } }
    /// "2 + 6 + 2 MIN" — reading time, then each task's own time, in order.
    var timingLabel: String {
        ([readingSeconds] + tasks.map(\.seconds)).map(AMCTask.minutes).joined(separator: " + ") + " MIN"
    }
}

// MARK: - Results

struct AMCDomainMark: Identifiable {
    var id: String { key }
    let key: String, name: String, score: Int, reason: String, evidence: [String]
}
struct AMCKeyStep: Identifiable {
    let id = UUID()
    let text: String, observed: Bool, evidence: String
}
struct AMCMistake: Identifiable {
    let id = UUID()
    let quote: String, issue: String, better: String
}

struct AMCResult {
    let globalRating: Int
    let passed: Bool
    let domains: [AMCDomainMark]
    let keySteps: [AMCKeyStep]
    let mistakes: [AMCMistake]
    let unsafe: String?
    let globalReason: String
    let idealAnswer: [String]
    let summary: String
    let stationTitle: String
    let focus: AMCFocus
    let discipline: AMCDiscipline
    let curionAverage: Double?
    let passMark: Int
    /// The detailed debrief (nil until the server has written it).
    let debrief: AMCDebrief?
    /// Measured timing (nil for attempts marked before timing existed).
    let timing: AMCTiming?
    /// "pending" / "failed" while the debrief isn't ready.
    let debriefStatus: String?

    init?(_ result: [String: Any], globalRating: Int? = nil, passed: Bool? = nil,
          curionAverage: Double? = nil, passMark: Int = 4) {
        let g = globalRating ?? (result["global_rating"] as? Int) ?? 0
        guard g > 0 else { return nil }
        self.globalRating = g
        self.passMark = passMark
        self.passed = passed ?? (g >= passMark)
        domains = (result["domains"] as? [[String: Any]] ?? []).map {
            AMCDomainMark(key: $0["key"] as? String ?? "", name: $0["name"] as? String ?? "",
                          score: ($0["score"] as? Int) ?? Int(($0["score"] as? Double) ?? 0),
                          reason: $0["reason"] as? String ?? "", evidence: $0["evidence"] as? [String] ?? [])
        }
        keySteps = (result["key_steps"] as? [[String: Any]] ?? []).map {
            AMCKeyStep(text: $0["text"] as? String ?? "", observed: $0["observed"] as? Bool ?? false,
                       evidence: $0["evidence"] as? String ?? "")
        }
        mistakes = (result["mistakes"] as? [[String: Any]] ?? []).map {
            AMCMistake(quote: $0["quote"] as? String ?? "", issue: $0["issue"] as? String ?? "",
                       better: $0["better"] as? String ?? "")
        }
        let u = result["unsafe"] as? [String: Any]
        unsafe = (u?["flag"] as? Bool) == true ? (u?["reason"] as? String ?? "Unsafe practice") : nil
        globalReason = result["global_reason"] as? String ?? ""
        idealAnswer = result["ideal_answer"] as? [String] ?? []
        summary = result["summary"] as? String ?? ""
        let st = result["station"] as? [String: Any] ?? [:]
        stationTitle = st["title"] as? String ?? "AMC station"
        focus = AMCFocus(rawValue: st["main_focus"] as? String ?? "") ?? .history
        discipline = AMCDiscipline(rawValue: st["discipline"] as? String ?? "") ?? .medicine
        self.curionAverage = curionAverage
        let db = result["debrief"] as? [String: Any]
        debrief = AMCDebrief(db)
        debriefStatus = db?["status"] as? String
        timing = AMCTiming(result["timing"] as? [String: Any])
    }
}

/// One of the player's attempts (Insights / solved list).
struct AMCAttempt: Identifiable {
    let id: String
    let stationId: String
    let status: String
    let startedAt: Date?
    /// When it finished (marked stations), for chronological Insights.
    let endedAt: Date?
    let globalRating: Int?
    let passed: Bool?
    let result: [String: Any]?
    let stationTitle: String
    let discipline: AMCDiscipline
    let focus: AMCFocus

    init?(_ d: [String: Any]) {
        guard let id = d["id"] as? String, let sid = d["station_id"] as? String else { return nil }
        self.id = id; stationId = sid
        status = d["status"] as? String ?? ""
        startedAt = (d["started_at"] as? String).flatMap(AMCAttempt.parseDate)
        endedAt = (d["ended_at"] as? String).flatMap(AMCAttempt.parseDate)
        globalRating = d["global_rating"] as? Int
        passed = d["passed"] as? Bool
        result = d["result"] as? [String: Any]
        stationTitle = d["station_title"] as? String ?? "AMC station"
        discipline = AMCDiscipline(rawValue: d["discipline"] as? String ?? "") ?? .medicine
        focus = AMCFocus(rawValue: d["main_focus"] as? String ?? "") ?? .history
    }

    var isMarked: Bool { status == "completed" && globalRating != nil }

    static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
}

/// The 13 AMC assessment domains (display names).
enum AMCDomains {
    static let names: [String: String] = [
        "approach": "Approach to patient", "history": "History",
        "exam_choice": "Choice & technique of examination", "exam_accuracy": "Accuracy of examination",
        "equipment": "Familiarity with equipment", "procedure": "Performance of procedure",
        "explain_procedure": "Explanation of procedure", "commentary": "Commentary to examiner",
        "investigations_choice": "Choice of investigations",
        "investigations_interpretation": "Interpretation of investigation",
        "diagnosis": "Diagnosis / differentials", "management": "Management plan",
        "counselling": "Patient counselling / education",
    ]
    static func name(_ key: String) -> String { names[key] ?? key }
}
