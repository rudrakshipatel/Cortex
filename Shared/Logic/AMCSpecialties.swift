import Foundation

/// AMC exam mode: the specialty buckets inside each discipline (Medicine ▸
/// Cardiology, Gastroenterology…), and the pick behind "Random Case".
/// Keys are `AMCDiscipline` raw values. Kept free of UI so the harness can test it.
enum AMCSpecialties {
    private static let lists: [String: [String]] = [
        "medicine": [
            "Cardiology", "Dermatology", "Emergency Medicine", "Endocrinology", "Gastroenterology",
            "General Medicine", "Geriatric Medicine", "Haematology", "Infectious Diseases", "Nephrology",
            "Neurology", "Oncology", "Respiratory Medicine", "Rheumatology",
        ],
        "surgery": [
            "Breast Surgery", "Cardiothoracic Surgery", "Colorectal Surgery", "ENT", "General Surgery",
            "Neurosurgery", "Ophthalmology", "Orthopaedics", "Plastic Surgery", "Upper GI Surgery",
            "Urology", "Vascular Surgery",
        ],
        "womens_health": [
            "Antenatal Care", "Contraception", "Early Pregnancy", "Fertility", "General Women's Health",
            "Gynaecological Oncology", "Gynaecology", "Labour & Birth", "Menopause", "Postnatal Care",
            "Sexual Health", "Urogynaecology",
        ],
        "paediatrics": [
            "Adolescent Health", "Allergy & Immunology", "Cardiology", "Dermatology", "Development & Behaviour",
            "Endocrinology", "Gastroenterology", "General Paediatrics", "Haematology & Oncology",
            "Infectious Diseases", "Neonatology", "Nephrology & Urology", "Neurology", "Orthopaedics",
            "Respiratory Medicine",
        ],
        "mental_health": [
            "Addiction", "Anxiety Disorders", "Child & Adolescent", "Eating Disorders", "General Psychiatry",
            "Mood Disorders", "Older Persons", "Personality Disorders", "Psychosis", "Trauma & Stress",
        ],
    ]

    /// Where a station without a specialty goes.
    private static let general: [String: String] = [
        "medicine": "General Medicine", "surgery": "General Surgery", "womens_health": "General Women's Health",
        "paediatrics": "General Paediatrics", "mental_health": "General Psychiatry",
    ]

    static func sorted(_ names: [String]) -> [String] {
        names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// The specialties of a discipline, alphabetical.
    static func list(_ discipline: String) -> [String] { sorted(lists[discipline] ?? []) }

    /// The bucket a station belongs in: its specialty in our spelling, the general
    /// bucket when it has none, or its own words when it's a specialty we don't list.
    static func bucket(_ specialty: String?, in discipline: String) -> String {
        let raw = (specialty ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return general[discipline] ?? "General" }
        let key = spelling(raw)
        return (lists[discipline] ?? []).first { spelling($0) == key } ?? raw
    }

    /// Every bucket to show for a discipline, alphabetical: the fixed list plus any
    /// other specialty its stations use.
    static func buckets(_ discipline: String, stationSpecialties: [String?]) -> [String] {
        var names = lists[discipline] ?? []
        var seen = Set(names.map(spelling))
        for s in stationSpecialties {
            let b = bucket(s, in: discipline)
            if seen.insert(spelling(b)).inserted { names.append(b) }
        }
        return sorted(names)
    }

    /// Same word whatever the case, "and"/"&", or US/Australian spelling.
    private static func spelling(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: " and ", with: " & ")
            .replacingOccurrences(of: "ae", with: "e")
            .replacingOccurrences(of: "behavior", with: "behaviour")
            .replacingOccurrences(of: "labor", with: "labour")
    }

    /// "Random Case": any case the player may open, one they haven't practised when
    /// there is one, and not the same as last time when there's a choice.
    /// nil = nothing here is open to this player.
    static func randomPick(open: [String], practised: Set<String>, last: String?) -> String? {
        let fresh = open.filter { !practised.contains($0) }
        let pool = fresh.isEmpty ? open : fresh
        return pool.filter { $0 != last }.randomElement() ?? pool.randomElement()
    }
}
