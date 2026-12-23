import Foundation

// Client-side models for the Simulator Cases module. These carry only the SAFE
// intro metadata the server is willing to ship — never ground truth, findings,
// correct diagnosis, or the scoring rubric (those stay server-side).

struct SimPersonality {
    var anxiety = "moderate", cooperation = "high", talkativeness = "medium"
    var healthLiteracy = "average", language = "english"
    init(_ d: [String: Any]) {
        anxiety = d["anxiety"] as? String ?? anxiety
        cooperation = d["cooperation"] as? String ?? cooperation
        talkativeness = d["talkativeness"] as? String ?? talkativeness
        healthLiteracy = d["health_literacy"] as? String ?? healthLiteracy
        language = d["language"] as? String ?? language
    }
}

/// Available option menus (labels only — correctness lives on the server).
struct SimMenus {
    var exam: [String] = []
    var investigations: [String] = []
    var diagnosis: [String] = []
    var treatment: [String] = []
    init(_ d: [String: Any]) {
        exam = d["exam"] as? [String] ?? []
        investigations = d["investigations"] as? [String] ?? []
        diagnosis = d["diagnosis"] as? [String] ?? []
        treatment = d["treatment"] as? [String] ?? []
    }
}

struct SimCase: Identifiable {
    let id: String
    let slug: String
    let title: String
    let difficulty: String
    let estMinutes: Int
    // From `intro`:
    let patientName: String
    let patientAge: Int
    /// Optional age in months for infants/toddlers (`intro.patient.age_months`);
    /// `patientAge` stays in whole years so age-band logic keeps working.
    let patientAgeMonths: Int?
    /// Optional age in days for newborns (`intro.patient.age_days`).
    let patientAgeDays: Int?
    let patientSex: String
    let avatar: String
    /// The case's fixed character (`intro.patient.cast`, "patient-N"), stored when
    /// the case was added. Nil for cases saved before 2026-12-21 (see PatientAvatar).
    let cast: String?
    let chiefComplaint: String
    let personality: SimPersonality
    let menus: SimMenus
    let guidelines: [String]        // guideline links pasted when the case was authored
    /// Admin-authored specialty override (from `intro.specialty`). When set, it wins
    /// over the inferred specialty so cases bucket exactly where the admin wants.
    let authoredSpecialty: String?
    /// Player-made cases (Make your own cases) carry their own timer, 6–20 min.
    let customMinutes: Int?
    /// True for a case the player generated (never an official Curion case).
    let userMade: Bool

    /// Build from a `get_simulator_cases` row.
    init?(_ d: [String: Any]) {
        guard let id = d["id"] as? String else { return nil }
        self.id = id
        slug = d["slug"] as? String ?? ""
        title = d["title"] as? String ?? "Simulator Case"
        difficulty = d["difficulty"] as? String ?? "Resident"
        estMinutes = d["est_minutes"] as? Int ?? 12
        let intro = d["intro"] as? [String: Any] ?? [:]
        let p = intro["patient"] as? [String: Any] ?? [:]
        patientName = p["name"] as? String ?? "Patient"
        patientAge = p["age"] as? Int ?? 0
        patientAgeMonths = p["age_months"] as? Int
        patientAgeDays = p["age_days"] as? Int
        patientSex = (p["sex"] as? String ?? "").capitalized
        avatar = p["avatar"] as? String ?? "case-img-1"
        cast = p["cast"] as? String
        chiefComplaint = intro["chief_complaint"] as? String ?? ""
        personality = SimPersonality(intro["personality"] as? [String: Any] ?? [:])
        menus = SimMenus(intro["menus"] as? [String: Any] ?? [:])
        guidelines = SimCase.parseGuidelines(intro)
        authoredSpecialty = SimCase.parseSpecialty(intro)
        customMinutes = SimCase.parseMinutes(intro)
        userMade = intro["user_made"] as? Bool ?? false
    }

    /// Build from the `sim_start_encounter` intro payload (same shape, id passed in).
    init(id: String, intro: [String: Any], title: String, difficulty: String, estMinutes: Int, slug: String) {
        self.id = id; self.slug = slug; self.title = title
        self.difficulty = difficulty; self.estMinutes = estMinutes
        let p = intro["patient"] as? [String: Any] ?? [:]
        patientName = p["name"] as? String ?? "Patient"
        patientAge = p["age"] as? Int ?? 0
        patientAgeMonths = p["age_months"] as? Int
        patientAgeDays = p["age_days"] as? Int
        patientSex = (p["sex"] as? String ?? "").capitalized
        avatar = p["avatar"] as? String ?? "case-img-1"
        cast = p["cast"] as? String
        chiefComplaint = intro["chief_complaint"] as? String ?? ""
        personality = SimPersonality(intro["personality"] as? [String: Any] ?? [:])
        menus = SimMenus(intro["menus"] as? [String: Any] ?? [:])
        guidelines = SimCase.parseGuidelines(intro)
        authoredSpecialty = SimCase.parseSpecialty(intro)
        customMinutes = SimCase.parseMinutes(intro)
        userMade = intro["user_made"] as? Bool ?? false
    }

    /// Age as shown to the player: "3 days" / "16 months" when the case gives
    /// days or months, else whole years.
    var patientAgeText: String {
        if let d = patientAgeDays, d > 0 { return d == 1 ? "1 day" : "\(d) days" }
        if let m = patientAgeMonths, m > 0 { return m == 1 ? "1 month" : "\(m) months" }
        return "\(patientAge)"
    }

    static func parseMinutes(_ intro: [String: Any]) -> Int? {
        let raw = (intro["countdown_minutes"] as? Int) ?? (intro["countdown_minutes"] as? Double).map { Int($0) }
        guard let m = raw else { return nil }
        return min(20, max(6, m))
    }

    static func parseSpecialty(_ intro: [String: Any]) -> String? {
        let s = (intro["specialty"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    static func parseGuidelines(_ intro: [String: Any]) -> [String] {
        if let arr = intro["guidelines"] as? [String] { return arr.filter { !$0.isEmpty } }
        if let s = intro["guidelines"] as? String, !s.isEmpty { return [s] }
        return []
    }

    /// Portrait matched to the patient's age & sex (Cortex character set), chosen
    /// deterministically so a case always shows the same face.
    var characterImage: String { SimCharacters.pick(age: patientAge, sex: patientSex, seed: id) }

    /// The talking-avatar HTML (patient-1 … patient-30) for the live encounter,
    /// picked by the patient's age band + sex from the 12 character animations, and
    /// STABLE per case (same patient always gets the same face). Curated pools:
    ///   young (<35), adult (35–59), older (≥60) × male / female.
    /// Per-case character overrides — art direction for specific cases where the
    /// deterministic pool pick isn't wanted. Keyed by case slug. Must be a valid
    /// talking-avatar name (patient-1 … patient-30).
    static var avatarOverrides: [String: String] { PatientAvatar.overrides }

    var avatarName: String {
        if let forced = Self.avatarOverrides[slug] { return forced }
        // The SPEAKING character (patient, or the relative for a young child /
        // a patient who can't give a history) — see PatientAvatar.
        return PatientAvatar.resolve(stored: cast, age: patientAge, sex: patientSex,
                                     text: chiefComplaint + " " + title, seed: id)
    }

    /// The one simulator case free players can play — "A Sudden Fluttering Heart"
    /// (the AFib-with-RVR case). It's a Cardiology case, so it surfaces in the
    /// first (alphabetical) specialty bucket. Everything else is Pro-only.
    var isFree: Bool {
        slug == "MED_SIM_CV_003_AFIB_RVR" ||
        title.caseInsensitiveCompare("A Sudden Fluttering Heart") == .orderedSame
    }

    /// Countdown shown during the encounter: official cases run 15 minutes; a
    /// player-made case runs the time the player chose (6–20).
    var countdownMinutes: Int { customMinutes ?? 15 }

    /// The specialty NAME inferred from the title + chief complaint, kept in the
    /// same order as `specialtyIcon` so the Simulator list can bucket cases by
    /// specialty the way Practice does. There's no authored specialty on the
    /// server, so this is best-effort; falls back to "General Medicine".
    var specialty: String {
        if let a = authoredSpecialty { return a }   // admin override wins
        let t = (title + " " + chiefComplaint).lowercased()
        func any(_ ws: [String]) -> Bool { ws.contains { t.contains($0) } }
        if any(["stroke", "mca", "seizure", "weakness", "aphas", "speech", "paralys",
                "numb", "migraine", "headache", "brain", "tremor", "parkinson", "meningitis"]) {
            return "Neurology"
        }
        if any(["chest pain", "chest", "heart", "cardiac", "palpitation", "angina",
                "arrhythm", "myocard", " mi ", "syncope"]) {
            return "Cardiology"
        }
        if any(["breath", "cough", "wheeze", "asthma", "lung", "pneumon", "copd",
                "respiratory", "dyspn", "haemoptysis", "hemoptysis"]) {
            return "Pulmonology"
        }
        if any(["dehydrat", "thirst", "diaper", "keep anything down", "watery stool",
                "urine", "kidney", "renal", "puffy", "oedema", "edema", "oliguria"]) {
            return "Nephrology"
        }
        if any(["skin", "rash", "redness", "swollen", "lesion", "itch", "blister", "hot leg"]) {
            return "Dermatology"
        }
        if any(["eye", "vision", "blurred", "sight"]) { return "Ophthalmology" }
        if any(["diabet", "thyroid", "glucose", "insulin", "losing weight", "weight loss", "hormone"]) {
            return "Endocrinology"
        }
        if any(["stool", "diarrh", "vomit", "nausea", "abdominal", "belly", "jaundice",
                "liver", "hepat", "stomach", "bowel"]) {
            return "Gastroenterology"
        }
        if patientAge <= 12 || any(["child", "infant", "baby", "toddler"]) { return "Paediatrics" }
        return "General Medicine"
    }

}

/// Maps a patient's age + sex to a character portrait asset.
enum SimCharacters {
    static func pick(age: Int, sex: String, seed: String) -> String {
        let s = sex.lowercased()
        let female = s.hasPrefix("f")
        let male = s.hasPrefix("m")
        let options: [String]
        if age <= 3 {
            options = ["sim-infant"]
        } else if age <= 12 {
            options = female ? ["sim-girl", "sim-girl-older"]
                    : male   ? ["sim-boy", "sim-boy-older"]
                    :          ["sim-boy", "sim-girl", "sim-boy-older", "sim-girl-older"]
        } else if age <= 44 {
            options = female ? ["sim-woman", "sim-woman-2"]
                    : male   ? ["sim-man"]
                    :          ["sim-man", "sim-woman", "sim-woman-2"]
        } else if age <= 64 {
            options = female ? ["sim-woman-mid"]
                    : male   ? ["sim-man-mid"]
                    :          ["sim-man-mid", "sim-woman-mid"]
        } else {
            options = female ? ["sim-woman-old"]
                    : male   ? ["sim-man-old"]
                    :          ["sim-man-old", "sim-woman-old"]
        }
        let h = seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return options[h % max(1, options.count)]
    }
}

/// The phases of a simulated encounter.
enum SimPhase: String, CaseIterable {
    case intro, history, exam, investigations, diagnosis, treatment, debrief
    var label: String {
        switch self {
        case .intro:          return "Introduction"
        case .history:        return "History"
        case .exam:           return "Examination"
        case .investigations: return "Investigations"
        case .diagnosis:      return "Diagnosis"
        case .treatment:      return "Treatment"
        case .debrief:        return "Debrief"
        }
    }
}

/// One line in the live voice transcript.
struct SimTranscriptLine: Identifiable {
    let id = UUID()
    let speaker: Speaker
    var text: String
    enum Speaker { case doctor, patient }
}

/// Final deterministic score returned by the server.
struct SimScore {
    let overall, history, examination, investigations, diagnosis, treatment: Int
    init?(_ d: [String: Any]) {
        func n(_ k: String) -> Int { (d[k] as? Int) ?? Int((d[k] as? Double) ?? 0) }
        guard d["overall"] != nil else { return nil }
        overall = n("overall"); history = n("history"); examination = n("examination")
        investigations = n("investigations"); diagnosis = n("diagnosis"); treatment = n("treatment")
    }

    /// From the Orchestrator's `evaluation` object (12 deterministic categories).
    /// The bars map to the five clinical stages the encounter UI shows.
    init?(evaluation d: [String: Any]) {
        guard let o = d["overallScore"] as? Int ?? (d["overallScore"] as? Double).map(Int.init) else { return nil }
        let cats = d["categoryScores"] as? [String: Any] ?? [:]
        func n(_ k: String) -> Int { (cats[k] as? Int) ?? Int((cats[k] as? Double) ?? 0) }
        overall = o
        history = n("historyTaking")
        examination = n("physicalExamination")
        investigations = n("investigationSelection")
        diagnosis = n("diagnosis")
        treatment = n("management")
    }
}
