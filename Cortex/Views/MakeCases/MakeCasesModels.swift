import Foundation
import PDFKit

// =============================================================================
// Make Your Own Cases — models + store.
//
// A player picks a symptom or a diagnosis, a level, a timer and a source (Curion's
// library, or their own guideline PDF); the server (functions/v1/user-case)
// writes a full simulator case in the background. The finished case is an
// ordinary simulator case only this player can see, so it plays through the
// existing encounter, AI patient, investigations, scoring and debrief.
// =============================================================================

enum MakeCaseMode: String, CaseIterable, Identifiable {
    case symptom, diagnosis
    var id: String { rawValue }
    var title: String { self == .symptom ? "Symptom" : "Diagnosis" }
    var sub: String {
        self == .symptom ? "Dr. Vix picks a fitting diagnosis — revealed in the debrief"
                         : "You choose the condition the patient has"
    }
}

enum MakeCaseLevel: String, CaseIterable, Identifiable {
    case medicalStudent = "medical_student", intern, resident, random
    var id: String { rawValue }
    var title: String {
        switch self {
        case .medicalStudent: return "Medical student"
        case .intern:         return "Intern"
        case .resident:       return "Resident"
        case .random:         return "Random"
        }
    }
    var sub: String {
        switch self {
        case .medicalStudent: return "Classic presentation, clear clues"
        case .intern:         return "Typical case with a few distractors"
        case .resident:       return "Atypical features, tougher decisions"
        case .random:         return "Any of the three — a surprise"
        }
    }
}

enum MakeCaseSource: String { case library, pdf }

/// The languages a case can be written in. Only English for now.
enum MakeCaseLanguage: String, CaseIterable, Identifiable {
    case english, german, spanish, portuguese
    var id: String { rawValue }
    var title: String {
        switch self {
        case .english: return "English"
        case .german: return "German"
        case .spanish: return "Spanish"
        case .portuguese: return "Portuguese"
        }
    }
    var available: Bool { self == .english }
    /// The language's own name, shown in the picker.
    var nativeTitle: String {
        switch self {
        case .english: return "English"
        case .german: return "Deutsch"
        case .spanish: return "Español"
        case .portuguese: return "Português"
        }
    }
}

/// One of the player's cases (My cases).
struct UserCaseItem: Identifiable, Equatable {
    enum Status: String { case generating, ready, failed }
    let id: String
    let status: Status
    let stage: String?
    let mode: MakeCaseMode
    /// Short label: the presentation, or the diagnosis when the player named one.
    let topic: String
    /// What the player actually typed, when it says more than the label.
    let brief: String?
    let levelChoice: MakeCaseLevel
    /// The level actually used (resolves "Random"), once the case is written.
    let levelLabel: String?
    let minutes: Int
    let source: MakeCaseSource
    let pdfName: String?
    let errorCode: String?
    let errorMessage: String?
    let creditsUsed: Double
    let createdAt: Date?
    let caseId: String?
    let caseTitle: String?
    /// The playable case (ready only). Not Equatable — compared via `caseId`.
    let simCase: SimCase?

    static func == (a: UserCaseItem, b: UserCaseItem) -> Bool {
        a.id == b.id && a.status == b.status && a.stage == b.stage && a.caseId == b.caseId && a.caseTitle == b.caseTitle
    }

    init?(_ d: [String: Any]) {
        guard let id = d["id"] as? String else { return nil }
        self.id = id
        status = Status(rawValue: d["status"] as? String ?? "") ?? .failed
        stage = d["stage"] as? String
        mode = MakeCaseMode(rawValue: d["mode"] as? String ?? "") ?? .symptom
        topic = d["topic"] as? String ?? ""
        brief = (d["brief"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        levelChoice = MakeCaseLevel(rawValue: d["difficulty_choice"] as? String ?? "") ?? .random
        levelLabel = d["difficulty"] as? String
        minutes = (d["minutes"] as? Int) ?? 15
        source = MakeCaseSource(rawValue: d["source"] as? String ?? "") ?? .library
        pdfName = d["pdf_name"] as? String
        errorCode = d["error_code"] as? String
        errorMessage = d["error_message"] as? String
        creditsUsed = (d["credits_used"] as? Double) ?? (d["credits_used"] as? Int).map(Double.init) ?? 0
        createdAt = (d["created_at"] as? String).flatMap(UserCaseItem.parseDate)
        if let c = d["case"] as? [String: Any], let sc = SimCase(c) {
            caseId = sc.id; caseTitle = sc.title; simCase = sc
        } else {
            caseId = nil; caseTitle = nil; simCase = nil
        }
    }

    /// Demo / preview rows.
    init(id: String, status: Status, stage: String?, mode: MakeCaseMode, topic: String, level: MakeCaseLevel,
         levelLabel: String?, minutes: Int, source: MakeCaseSource, pdfName: String? = nil,
         errorCode: String? = nil, errorMessage: String? = nil, createdAt: Date? = Date(), simCase: SimCase? = nil,
         brief: String? = nil) {
        self.id = id; self.status = status; self.stage = stage; self.mode = mode; self.topic = topic; self.brief = brief
        self.levelChoice = level; self.levelLabel = levelLabel; self.minutes = minutes; self.source = source
        self.pdfName = pdfName; self.errorCode = errorCode; self.errorMessage = errorMessage
        self.creditsUsed = 0; self.createdAt = createdAt
        self.caseId = simCase?.id; self.caseTitle = simCase?.title; self.simCase = simCase
    }

    private static func parseDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    /// The headline on the My cases card: the case title once written, else what the player typed.
    var displayTitle: String { caseTitle ?? topic }
    /// "Intern" / "Random" while writing (the level is resolved by the server).
    var levelText: String { levelLabel ?? levelChoice.title }
}

/// A PDF the player picked, checked on the device first (PDF, ≤ 20 pages, ≤ 15 MB).
struct PickedGuidelinePDF: Equatable {
    let name: String
    let data: Data
    let pages: Int

    static let maxPages = 20
    static let maxBytes = 15 * 1024 * 1024

    enum Problem: Error { case unreadable, tooLong(Int), tooBig }

    static func load(_ url: URL) -> Result<PickedGuidelinePDF, Problem> {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), data.count > 4 else { return .failure(.unreadable) }
        if data.count > maxBytes { return .failure(.tooBig) }
        guard data.prefix(4) == Data("%PDF".utf8), let doc = PDFDocument(data: data), doc.pageCount > 0
        else { return .failure(.unreadable) }
        if doc.pageCount > maxPages { return .failure(.tooLong(doc.pageCount)) }
        return .success(PickedGuidelinePDF(name: url.lastPathComponent, data: data, pages: doc.pageCount))
    }

    static func message(_ p: Problem) -> String {
        switch p {
        case .unreadable: return "That file couldn't be read. Please choose a PDF guideline."
        case .tooLong(let n): return "That PDF has \(n) pages. Please upload one with 20 pages or fewer."
        case .tooBig: return "That PDF is larger than 15 MB. Please choose a smaller file."
        }
    }
}

/// Everything the Develop case form sends.
struct MakeCaseRequest: Equatable {
    /// The player's own description of the case (a symptom, a patient or a diagnosis).
    /// The server works out whether it names a diagnosis.
    var topic: String = ""
    var level: MakeCaseLevel = .intern
    var language: MakeCaseLanguage = .english
    var minutes: Int = 15
    var source: MakeCaseSource = .library
    var pdf: PickedGuidelinePDF? = nil

    var trimmedTopic: String { topic.trimmingCharacters(in: .whitespacesAndNewlines) }
    var ready: Bool { trimmedTopic.count >= 2 && (source == .library || pdf != nil) }
}

/// What starting a generation came back with.
enum MakeCaseStart: Equatable {
    case started(jobId: String)
    case suggestion(String)                // "Did you mean …?"
    case notEnoughInfo(String)             // offer to upload a PDF
    case proRequired
    case noCredits
    case busy(jobId: String?, message: String)
    case failed(String)
}

// MARK: - Store

@MainActor
final class MakeCasesStore: ObservableObject {
    @Published private(set) var items: [UserCaseItem] = []
    @Published private(set) var loaded = false
    @Published private(set) var loading = false
    @Published var loadError: String?
    /// A Develop-case request is being sent.
    @Published private(set) var submitting = false
    /// The job the loading screen is following.
    @Published var watching: String?

    private let sb = SupabaseService.shared
    private var poller: Task<Void, Never>?
    /// The PDF already uploaded for the current form (re-used after "Did you mean …?").
    private var uploaded: (data: Data, path: String)?

    /// Ready cases, as playable simulator cases (for resuming an unfinished one).
    var readyCases: [SimCase] { items.compactMap(\.simCase) }
    var anyWriting: Bool { items.contains { $0.status == .generating } }

    func item(_ id: String?) -> UserCaseItem? { items.first { $0.id == id } }

    func load() async {
        #if DEBUG
        if MakeCasesDemo.on { if !loaded { items = MakeCasesDemo.items(); loaded = true }; return }
        #endif
        loading = true
        let r = await sb.myUserCases()
        loading = false
        if let list = r.items { items = list; loaded = true; loadError = nil }
        else { loadError = r.error }
        pollIfNeeded()
    }

    /// Poll while a case is being written (the list shows Writing… and the loading screen ticks).
    private func pollIfNeeded() {
        guard anyWriting, poller == nil else { return }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                guard let self else { return }
                let r = await self.sb.myUserCases()
                if let list = r.items { self.items = list }
                if !self.anyWriting { break }
            }
            self?.poller = nil
        }
    }

    func stopPolling() { poller?.cancel(); poller = nil }

    func start(_ req: MakeCaseRequest, confirmed: Bool) async -> MakeCaseStart {
        guard !submitting else { return .failed("Already sending…") }
        submitting = true
        defer { submitting = false }
        #if DEBUG
        if MakeCasesDemo.on { return await demoStart(req, confirmed: confirmed) }
        #endif
        var pdfPath: String?
        if req.source == .pdf, let pdf = req.pdf {
            if let u = uploaded, u.data == pdf.data { pdfPath = u.path }
            else {
                guard let path = await sb.uploadUserCasePDF(pdf.data) else {
                    return .failed("Your PDF couldn't be uploaded. Check your connection and try again.")
                }
                uploaded = (pdf.data, path); pdfPath = path
            }
        }
        let r = await sb.startUserCase(req, pdfPath: pdfPath, confirmed: confirmed)
        switch r {
        case .started(let id):
            uploaded = nil
            watching = id
            await load()
        case .notEnoughInfo, .proRequired, .noCredits, .busy:
            uploaded = nil   // the server removed the upload
        default: break
        }
        return r
    }

    func delete(_ item: UserCaseItem) async -> Bool {
        #if DEBUG
        if MakeCasesDemo.on { items.removeAll { $0.id == item.id }; return true }
        #endif
        let ok = await sb.deleteUserCase(item.id)
        if ok { items.removeAll { $0.id == item.id } }
        return ok
    }

    #if DEBUG
    // Local walk-through of a generation (no server), for screenshots.
    private func demoStart(_ req: MakeCaseRequest, confirmed: Bool) async -> MakeCaseStart {
        try? await Task.sleep(nanoseconds: 700_000_000)
        let t = req.trimmedTopic.lowercased()
        if !confirmed, t == "chest pian" { return .suggestion("Chest pain") }
        if t == "zzz" || t == "qwerty" { return .notEnoughInfo("There isn't enough information on this topic. Please upload a guideline PDF.") }
        let id = UUID().uuidString.lowercased()
        let row = UserCaseItem(id: id, status: .generating, stage: req.source == .pdf ? "reading" : "searching",
                               mode: .symptom, topic: req.trimmedTopic, level: req.level, levelLabel: nil,
                               minutes: req.minutes, source: req.source, pdfName: req.pdf?.name)
        items.insert(row, at: 0)
        watching = id
        Task { await demoRun(id, req) }
        return .started(jobId: id)
    }

    private func demoRun(_ id: String, _ req: MakeCaseRequest) async {
        let stages = ["choosing", "writing", "findings", "safety"]
        let fast = ProcessInfo.processInfo.environment["CX_MYOC_FAST"] != nil
        for s in stages {
            try? await Task.sleep(nanoseconds: fast ? 900_000_000 : 3_000_000_000)
            replace(id) { $0.with(stage: s) }
        }
        try? await Task.sleep(nanoseconds: fast ? 900_000_000 : 2_500_000_000)
        let level = req.level == .random ? MakeCaseLevel.intern : req.level
        replace(id) { $0.with(status: .ready, stage: "done", levelLabel: level.title,
                              simCase: MakeCasesDemo.simCase(id: "demo-\(id.prefix(6))", title: "Tight Chest on the Stairs",
                                                             minutes: req.minutes, level: level.title)) }
    }

    private func replace(_ id: String, _ f: (UserCaseItem) -> UserCaseItem) {
        if let i = items.firstIndex(where: { $0.id == id }) { items[i] = f(items[i]) }
    }
    #endif
}

#if DEBUG
extension UserCaseItem {
    func with(status: Status? = nil, stage: String? = nil, levelLabel: String? = nil, simCase: SimCase? = nil) -> UserCaseItem {
        UserCaseItem(id: id, status: status ?? self.status, stage: stage ?? self.stage, mode: mode, topic: topic,
                     level: levelChoice, levelLabel: levelLabel ?? self.levelLabel, minutes: minutes, source: source,
                     pdfName: pdfName, errorCode: errorCode, errorMessage: errorMessage, createdAt: createdAt,
                     simCase: simCase ?? self.simCase, brief: brief)
    }
}

/// `CX_MYOC_DEMO=1` (Debug only): Make Your Own Cases runs on local sample data —
/// unlocked, three sample cases, and a fake generation — so the screens can be
/// checked without the server. `CX_MYOC_DEMO=locked` shows the free (locked) state.
/// `CX_MYOC_SCREEN=develop|mycases|loading` opens straight on that screen.
enum MakeCasesDemo {
    static var value: String? { ProcessInfo.processInfo.environment["CX_MYOC_DEMO"] }
    static var on: Bool { value != nil }
    static var locked: Bool { value == "locked" }
    static var screen: String? { ProcessInfo.processInfo.environment["CX_MYOC_SCREEN"] }

    static func simCase(id: String, title: String, minutes: Int, level: String,
                        name: String = "Daniel Okafor", age: Int = 58, sex: String = "male",
                        complaint: String = "It feels like a band squeezing my chest when I climb the stairs.",
                        specialty: String = "Cardiology") -> SimCase {
        SimCase(id: id, intro: [
            "patient": ["name": name, "age": age, "sex": sex, "avatar": "case-img-3"],
            "chief_complaint": complaint, "specialty": specialty,
            "countdown_minutes": minutes, "user_made": true,
            "menus": ["exam": [], "investigations": [], "diagnosis": [], "treatment": []],
        ], title: title, difficulty: level, estMinutes: minutes, slug: "USR_DEMO\(id.prefix(4))")
    }

    static func items() -> [UserCaseItem] {
        [
            UserCaseItem(id: "d1", status: .ready, stage: "done", mode: .symptom, topic: "Chest pain", level: .random,
                         levelLabel: "Intern", minutes: 12, source: .library, createdAt: Date().addingTimeInterval(-3600),
                         simCase: simCase(id: "demo-1", title: "Tight Chest on the Stairs", minutes: 12, level: "Intern")),
            UserCaseItem(id: "d2", status: .ready, stage: "done", mode: .diagnosis, topic: "Diabetic ketoacidosis",
                         level: .resident, levelLabel: "Resident", minutes: 18, source: .pdf, pdfName: "DKA-guideline.pdf",
                         createdAt: Date().addingTimeInterval(-86400),
                         simCase: simCase(id: "demo-2", title: "Thirsty, Tired and Breathing Fast", minutes: 18, level: "Resident",
                                          name: "Aisha Rahman", age: 19, sex: "female",
                                          complaint: "I've been throwing up all night and I can't stop drinking water.",
                                          specialty: "Endocrinology")),
            UserCaseItem(id: "d3", status: .failed, stage: "failed", mode: .symptom, topic: "Hiccups", level: .medicalStudent,
                         levelLabel: nil, minutes: 15, source: .library, errorCode: "not_enough_info",
                         errorMessage: "There isn't enough information on this topic. Please upload a guideline PDF.",
                         createdAt: Date().addingTimeInterval(-2 * 86400)),
        ]
    }
}
#endif
