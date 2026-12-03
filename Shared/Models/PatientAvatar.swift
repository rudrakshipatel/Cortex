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
            // The historian is a PARENT. Only a named father overrides the default
            // mother. "son"/"daughter" describe the CHILD, never the speaker.
            let father = ["father", " dad ", "papa", "his dad", "her dad"].contains { t.contains($0) } &&
                !["mother", "mum", "mom"].contains { t.contains($0) }
            return father ? .father : .mother
        }
        // An adult who can't give their own history → an accompanying relative.
        let wife = t.contains("wife"), husband = t.contains("husband")
        if wife && !husband { return .mother }     // reuse the adult-woman pool
        if husband && !wife { return .father }      // reuse the adult-man pool
        return .relative
    }
}
