import SwiftUI

/// A specialty's illustrated sticker (heart for Cardiology, brain for Neurology, …):
/// full-colour drawing with a white die-cut edge, a soft drop shadow and a small
/// hand-placed tilt. Assets are `spec-<name>` in Shared/Assets.xcassets.
///
/// `size` is the sticker's visual size; the PNGs carry transparent margin, so the
/// image is drawn larger and allowed to overflow its `size × size` frame.
struct SpecialtySticker: View {
    let specialty: String
    var size: CGFloat = 64
    /// Override the automatic per-specialty tilt (degrees).
    var tilt: Double? = nil

    var body: some View {
        Image(Self.asset(for: specialty))
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size * 1.45, height: size * 1.45)
            .shadow(color: CX.inkFixed.opacity(0.28), radius: 2.5, y: 2.5)
            .rotationEffect(.degrees(tilt ?? Self.tilt(for: specialty)))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// A stable tilt in −6…+6° per specialty, so each sticker sits slightly
    /// differently but never changes between launches.
    static func tilt(for specialty: String) -> Double {
        let sum = specialty.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return Double(sum % 5 - 2) * 3
    }

    /// Maps any specialty name (simulator buckets, case-library names, MCQ
    /// specialties) to its sticker asset. Falls back to the stethoscope.
    static func asset(for specialty: String) -> String {
        let s = specialty.lowercased()
        func any(_ keys: [String]) -> Bool { keys.contains { s.contains($0) } }
        let words = Set(s.split(whereSeparator: { !$0.isLetter }).map(String.init))
        if any(["cardio", "heart", "cardiac"])                               { return "spec-cardiology" }
        if any(["neuro", "nervous", "stroke"])                               { return "spec-neurology" }
        if any(["psychiat", "mental", "psych"])                              { return "spec-psychiatry" }
        if any(["ophthal", "eye", "optic", "vision", "retina"])              { return "spec-ophthalmology" }
        if any(["pulmon", "respir", "lung", "chest"])                        { return "spec-pulmonology" }
        if any(["nephro", "renal", "kidney"])                                { return "spec-nephrology" }
        if any(["gastro", "digest", "bowel", "stomach"]) || words.contains("gi") { return "spec-gastroenterology" }
        if any(["hepat", "liver"])                                           { return "spec-hepatology" }
        if any(["ortho", "bone", "fracture", "musculo", "spine"])            { return "spec-orthopaedics" }
        if any(["rheumat", "arthrit", "autoimmun", "joint"])                 { return "spec-rheumatology" }
        if any(["derm", "skin"])                                             { return "spec-dermatology" }
        if any(["endocrin", "diabet", "thyroid", "hormone"])                 { return "spec-endocrinology" }
        if any(["hematol", "haematol", "blood"])                             { return "spec-haematology" }
        if any(["oncol", "cancer", "tumor", "tumour"])                       { return "spec-oncology" }
        if any(["infect", "microb", "viral", "bacter", "tropical"])          { return "spec-infectious" }
        if any(["urol", "bladder", "urinary", "prostate"])                   { return "spec-urology" }
        if any(["obstet", "gynec", "gynaec", "pregnan", "maternal"]) || s.contains("o&g") { return "spec-obgyn" }
        if any(["pediatr", "paediatr", "child", "neonat"])                   { return "spec-paediatrics" }
        if any(["emergen", "trauma", "critical", "resus"]) || words.contains("icu") { return "spec-emergency" }
        if any(["surg"])                                                     { return "spec-surgery" }
        if words.contains("ent") || any(["otolar", "otorhino", "throat"])    { return "spec-ent" }
        return "spec-medicine"
    }
}
