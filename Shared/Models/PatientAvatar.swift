import Foundation

/// Picks which animated patient character (patient-1 … patient-12, the bundled
/// talking-avatar HTML files) represents a case. Shared by Simulator cases and
/// practice (clinical) cases so both show the same cast of characters.
///
/// The character is whoever actually GIVES THE HISTORY: usually the patient, but
/// for a young child or a patient who can't speak for themselves it's the
/// accompanying relative. Pools are curated by age band + sex, and the pick is
/// stable per `seed` so a case always shows the same face.
enum PatientAvatar {
    enum Historian { case patient, mother, father, relative }

    /// - Parameters:
    ///   - age: patient age in years (use 1 for infants).
    ///   - sex: "Male" / "Female" (anything starting with m/f).
    ///   - text: title + chief complaint, read to decide who gives the history.
    ///   - seed: stable per-case string.
    static func pick(age: Int, sex: String, text: String, seed: String) -> String {
        let pool: [Int]
        switch historian(age: age, text: text) {
        case .patient:
            let male = sex.lowercased().hasPrefix("m")
            if male { pool = age >= 60 ? [6, 9] : (age < 35 ? [1, 3] : [10, 11]) }
            else    { pool = age >= 60 ? [5, 8] : (age < 35 ? [2, 12] : [4, 7]) }
        case .mother:   pool = [2, 4, 7, 8, 12]            // young-to-middle adult women
        case .father:   pool = [1, 3, 10, 11]              // young-to-middle adult men
        case .relative: pool = [1, 3, 4, 6, 7, 8, 10, 11]  // any mature adult (gender unknown)
        }
        let h = seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return "patient-\(pool[h % pool.count])"
    }

    /// Who gives the history: the patient, or — for a young child or a patient who
    /// can't speak for themselves — an accompanying relative, whose gender is
    /// inferred from the text (mother is the default parent historian).
    static func historian(age: Int, text: String) -> Historian {
        let t = text.lowercased()
        let youngChild = (age > 0 && age < 13) ||
            ["baby", "infant", "newborn", "neonate", "toddler", "preschool",
             "months old", "month old", "month-old", "week-old", "weeks-old", "day-old"].contains { t.contains($0) }
        let cannotSpeak = ["unconscious", "unrespons", "obtunded", "comatose", " coma",
            "altered mental", "altered conscious", "reduced conscious", "gcs ", "confused and",
            "cannot speak", "unable to speak", "non-verbal", "nonverbal", "aphas",
            "found down", "found collapsed", "brought in unconscious", "unarousable"].contains { t.contains($0) }
        guard youngChild || cannotSpeak else { return .patient }

        if youngChild {
            // The historian is a PARENT: whichever one the case says brought the
            // child / gives the history, else the mother. Same rule as the server's
            // historian.ts, which picks the parent's voice — keep them in step.
            return parentIsFather(t) ? .father : .mother
        }
        // An adult who can't give their own history → an accompanying relative.
        let wife = t.contains("wife"), husband = t.contains("husband")
        if wife && !husband { return .mother }     // reuse the adult-woman pool
        if husband && !wife { return .father }      // reuse the adult-man pool
        return .relative
    }

    // MARK: Which parent (mirror of supabase/functions/_shared/simulator/historian.ts)

    private static let mother = "(?:grand|step)?(?:mother|mum|mom|mummy|mommy|mama)"
    private static let father = "(?:grand|step)?(?:father|dad|daddy|papa)"
    private static let possessive = "(?:his|her|their|the|a|an|its|my)?\\s*(?:single\\s+|worried\\s+|anxious\\s+|young\\s+)?"
    private static let arrive = "(?:brought|accompanied|carried|presented|presents|comes|came|arrives|arrived|attends|attended|seen|escorted|rushed|taken)"
    private static let speak = "(?:reports?|says|said|states?|stated|notes?|noted|noticed|explains?|explained|describes?|described|is\\s+(?:worried|concerned|anxious)|was\\s+(?:worried|concerned)|brings|brought|gives|gave|provides|tells|told|recalls|mentions|complains)"

    private static func matches(_ pattern: String, _ t: String) -> Bool {
        t.range(of: pattern, options: .regularExpression) != nil
    }

    /// An explicit "brought in by her father" / "the mother reports" / "according to
    /// the dad" / "history given by the mother" phrase for this parent.
    private static func explicitly(_ who: String, _ t: String) -> Bool {
        [
            "\\b\(arrive)(?:\\s+(?:in|along|here|to\\s+\\w+))?\\s+(?:by|with)\\s+\(possessive)\(who)\\b",
            "\\b\(who)\\s+\(speak)\\b",
            "\\b(?:per|according\\s+to)\\s+\(possessive)\(who)\\b",
            "\\bhistory\\s+(?:is\\s+)?(?:given|provided|obtained|taken)\\s+(?:by|from)\\s+\(possessive)\(who)\\b",
        ].contains { matches($0, t) }
    }

    /// True when the father (not the mother) gives a young child's history.
    static func parentIsFather(_ text: String) -> Bool {
        let t = " " + text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") + " "
        let m = explicitly(mother, t), f = explicitly(father, t)
        if f && !m { return true }
        if m && !f { return false }
        return matches("\\b\(father)\\b", t) && !matches("\\b\(mother)\\b", t)
    }
}
