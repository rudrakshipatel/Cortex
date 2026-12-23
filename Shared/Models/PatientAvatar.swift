import Foundation

/// Picks which animated patient character (patient-1 … patient-30, the bundled
/// talking-avatar HTML files) represents a case. Shared by Simulator cases and
/// practice (clinical) cases so both show the same cast of characters.
///
/// The character is whoever actually GIVES THE HISTORY: usually the patient, but
/// for a young child or a patient who can't speak for themselves it's the
/// accompanying relative. Pools are curated by age band + sex, and the pick is
/// stable per `seed` so a case always shows the same face.
enum PatientAvatar {
    enum Historian { case patient, mother, father, relative }

    // MARK: A case's character is FIXED (user rule, 2026-12-21)
    //
    // Every case stores its character when it is added (`cast`: "patient-N" in
    // intro.patient for simulator / player-made cases, in the payload for practice
    // cases, in patient for AMC stations) and keeps it forever. Adding characters
    // only changes `Pools.current`, so only NEW cases get them.
    // Cases saved before this rule have no stored `cast`; they use `Pools.frozen`,
    // a copy of the cast as of 2026-12-17 (patient-1…30). NEVER edit `frozen`, or
    // those cases change face.

    struct Pools {
        let youngMan, man, olderMan, youngWoman, woman, olderWoman, mother, father, relative: [Int]

        /// The picker as of 2026-12-17. FROZEN — never edit.
        static let frozen = Pools(
            youngMan: [1, 3, 13, 14, 15, 21], man: [10, 11, 22, 25, 26], olderMan: [6, 9, 24],
            youngWoman: [2, 12, 16, 17, 18, 19, 20], woman: [4, 7, 23, 27, 28, 29], olderWoman: [5, 8, 30],
            mother: [2, 4, 7, 8, 12, 16, 17, 18, 19, 20, 23, 27, 28, 29],
            father: [1, 3, 10, 11, 13, 14, 21, 22, 25, 26],
            relative: [1, 3, 4, 6, 7, 8, 10, 11, 14, 21, 22, 23, 24, 25, 26, 28, 29, 30])

        /// Who NEW cases are drawn from. Add new characters HERE (and in the
        /// Flutter + server copies); existing cases are unaffected.
        // New cast: men <35 13 Jamaican, 14 Irish, 15 hoodie, 21 bearded;
        // men 35–59 22 glasses, 25 Korean, 26 salt-and-pepper; man ≥60 24 plaid;
        // women <35 16 curly, 17 cardigan, 18 dupatta, 19 auburn, 20 Swedish braid;
        // women 35–59 23 bob, 27 Jamaican, 28 Rebecca, 29 Filipina; woman ≥60 30 pearls.
        static let current = frozen
    }

    /// The character to SHOW: the case's stored one, else its frozen (pre-rule) pick.
    static func resolve(stored: String?, age: Int, sex: String, text: String, seed: String) -> String {
        if let s = stored?.trimmingCharacters(in: .whitespaces), isCharacter(s) { return s }
        return pick(age: age, sex: sex, text: text, seed: seed, pools: .frozen)
    }

    /// The character to STORE on a case being added now (current cast).
    static func assign(age: Int, sex: String, text: String, seed: String) -> String {
        pick(age: age, sex: sex, text: text, seed: seed, pools: .current)
    }

    /// Art-directed characters for specific simulator cases, keyed by slug.
    static let overrides: [String: String] = [
        "MED_SIM_NEURO_005_STROKE_R_MCA": "patient-7",   // Sudden Left-Sided Weakness — use a different girl
    ]

    /// A simulator case's character from its row fields (same inputs as SimCase).
    static func simCase(slug: String, title: String, intro: [String: Any], seed: String, pools: Pools) -> String {
        if let o = overrides[slug] { return o }
        let p = intro["patient"] as? [String: Any] ?? [:]
        return pick(age: p["age"] as? Int ?? 0, sex: (p["sex"] as? String ?? "").capitalized,
                    text: (intro["chief_complaint"] as? String ?? "") + " " + title, seed: seed, pools: pools)
    }

    /// An AMC station's character from its row fields (same inputs as AMCStation).
    static func amcStation(title: String, row: [String: Any], seed: String, pools: Pools) -> String {
        let p = row["patient"] as? [String: Any] ?? [:]
        let c = row["candidate"] as? [String: Any] ?? [:]
        let age = (p["age"] as? Int) ?? Int((p["age"] as? Double) ?? 0)
        return pick(age: age, sex: (p["sex"] as? String ?? "").capitalized,
                    text: (c["stem"] as? String ?? "") + " " + title, seed: seed, pools: pools)
    }

    /// "patient-N" for a character bundled with the app.
    static func isCharacter(_ name: String) -> Bool {
        guard name.hasPrefix("patient-"), Int(name.dropFirst(8)) != nil else { return false }
        return Bundle.main.url(forResource: name, withExtension: "html") != nil
    }

    /// - Parameters:
    ///   - age: patient age in years (use 1 for infants).
    ///   - sex: "Male" / "Female" (anything starting with m/f).
    ///   - text: title + chief complaint, read to decide who gives the history.
    ///   - seed: stable per-case string.
    static func pick(age: Int, sex: String, text: String, seed: String, pools: Pools = .frozen) -> String {
        let pool: [Int]
        switch historian(age: age, text: text) {
        case .patient:
            let male = sex.lowercased().hasPrefix("m")
            if male { pool = age >= 60 ? pools.olderMan : (age < 35 ? pools.youngMan : pools.man) }
            else    { pool = age >= 60 ? pools.olderWoman : (age < 35 ? pools.youngWoman : pools.woman) }
        case .mother:   pool = pools.mother     // young-to-middle adult women
        case .father:   pool = pools.father     // young-to-middle adult men
        case .relative: pool = pools.relative   // any mature adult (gender unknown)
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
