import SwiftUI
import UIKit

// MARK: - What goes on a skill's page

/// The notes for one skill, worked out from the Insights totals:
/// where you did well, where to improve, and a short summary — all in points.
struct SkillNotes {
    struct Point: Hashable { var text: String; var detail: String? = nil }

    let skill: Competency
    let average: Int?
    let didWell: [Point]
    let improve: [Point]
    let summary: [Point]

    /// Criteria at or above this average (out of 100) count as a strength.
    private static let strongAt = 70.0

    init(_ skill: Competency, _ t: CompetencyTotals) {
        self.skill = skill
        let avg = t.average(skill)
        average = avg.map { Int($0.rounded()) }
        let critPairs = t.criteria(for: skill)
        let scores = t.recentScores(skill)

        guard let avg else {
            didWell = []
            improve = []
            summary = [Point(text: "Not assessed yet — finish a simulator case and your notes for \(skill.label.lowercased()) will appear here.")]
            return
        }

        // Where you did well — your strongest rubric criteria.
        let crit = critPairs.map(\.tally)
        let strong = crit.filter { $0.percent >= Self.strongAt }.sorted { $0.percent > $1.percent }.prefix(3)
        var well = strong.map { Point(text: "\($0.label) — \(Int($0.percent.rounded()))%") }
        if well.isEmpty {
            if let best = crit.max(by: { $0.percent < $1.percent }), best.percent > 0 {
                well = [Point(text: "\(best.label) is your best area so far — \(Int(best.percent.rounded()))%.")]
            } else if avg >= Self.strongAt {
                well = [Point(text: "A strong \(Int(avg.rounded()))/100 average — keep doing what you're doing.")]
            } else {
                well = [Point(text: "Nothing consistently strong yet — every case builds it.")]
            }
        }
        didWell = well

        // Where to improve — weakest criteria with a tip, then recent case notes.
        let weak = critPairs.filter { $0.tally.percent < Self.strongAt }
            .sorted { $0.tally.percent < $1.tally.percent }.prefix(3)
        var imp = weak.map { c in
            Point(text: "\(c.tally.label) — \(Int(c.tally.percent.rounded()))%", detail: SkillNotes.tips[c.id])
        }
        for n in t.notes(for: skill).prefix(imp.isEmpty ? 3 : 2) {
            imp.append(Point(text: n, detail: "From a recent case"))
        }
        if imp.isEmpty {
            imp = [Point(text: avg >= Self.strongAt
                ? "No clear gaps — try harder cases to stretch this skill."
                : "Detailed pointers appear after your next simulator case.")]
        }
        improve = imp

        // Summary — plain facts, in points.
        var sum: [Point] = []
        let n = scores.count
        sum.append(Point(text: "Average \(Int(avg.rounded())) / 100 across \(n) case\(n == 1 ? "" : "s")."))
        sum.append(Point(text: SkillNotes.band(avg)))
        if n >= 4 {
            let last = scores.suffix(3), before = scores.dropLast(3)
            let lastAvg = Double(last.reduce(0, +)) / Double(last.count)
            let beforeAvg = Double(before.reduce(0, +)) / Double(before.count)
            let delta = Int((lastAvg - beforeAvg).rounded())
            if delta >= 5 { sum.append(Point(text: "Trending up — your last 3 cases averaged \(Int(lastAvg.rounded())), up \(delta).")) }
            else if delta <= -5 { sum.append(Point(text: "Slipping — your last 3 cases averaged \(Int(lastAvg.rounded())), down \(-delta).")) }
            else { sum.append(Point(text: "Holding steady over your last 3 cases.")) }
        }
        if let best = scores.max(), n >= 2 { sum.append(Point(text: "Best single case: \(best) / 100.")) }
        // Rank among the five skills.
        let ranked = Competency.allCases.compactMap { c in t.average(c).map { (c, $0) } }.sorted { $0.1 > $1.1 }
        if ranked.count >= 2, let pos = ranked.firstIndex(where: { $0.0 == skill }) {
            if pos == 0 { sum.append(Point(text: "Your strongest of the five skills.")) }
            else if pos == ranked.count - 1 { sum.append(Point(text: "Your weakest of the five skills — the one to focus on next.")) }
            else { sum.append(Point(text: "Ranked \(pos + 1) of \(ranked.count) among your skills.")) }
        }
        summary = sum
    }

    private static func band(_ avg: Double) -> String {
        switch avg {
        case 80...:   return "Excellent — consistently at a high standard."
        case 60..<80: return "Solid foundation, with a few gaps to close."
        case 40..<60: return "Developing — the points above will move it most."
        default:      return "Early days — focus on the basics above first."
        }
    }

    /// One coaching tip per rubric criterion (ids from the server's rubric).
    static let tips: [String: String] = [
        // History taking
        "h_structure": "Follow a set order: presenting complaint, its history, then past, drugs, family and social.",
        "h_presenting": "Use SOCRATES for every symptom — site, onset, character, radiation, timing, severity.",
        "h_associated": "Screen the symptoms that usually travel with the complaint before moving on.",
        "h_findings": "Ask for the key negatives too — they rule things out as much as positives rule in.",
        "h_background": "Always cover past history, medications, allergies and social history — even when rushed.",
        "h_redflags": "Ask the red-flag questions for the complaint early, before you settle on a diagnosis.",
        // Communication
        "c_empathy": "Name the patient's worry out loud — \"that sounds frightening\" — before moving on.",
        "c_explain": "Swap jargon for plain words and keep each explanation to one idea at a time.",
        "c_listening": "Start open, then narrow down; let the patient finish before your next question.",
        "c_respect": "Introduce yourself, ask how they'd like to be addressed, and ask before examining.",
        "c_rapport": "Signpost what you're doing next so the conversation flows instead of jumping.",
        "c_nextsteps": "End by explaining the plan and asking the patient to say it back in their own words.",
        // Management
        "m_investigations": "Order the tests that change management first — avoid a scattergun panel.",
        "m_interpretation": "Say what each result means for this patient and act on it.",
        "m_treatment": "Start the guideline first-line treatment for the working diagnosis.",
        "m_medsafety": "Check allergies, interactions, renal function and dose before every prescription.",
        "m_monitor": "Reassess vitals and symptoms after treatment and say what you'd do if they worsen.",
        "m_plan": "Finish with a clear plan — admit, refer or discharge — and the follow-up.",
        // Diagnosis
        "d_primary": "Pull the history, exam and results together before committing to a diagnosis.",
        "d_specificity": "Be specific — name the type, site or cause, not just the broad category.",
        "d_support": "Back your diagnosis with the findings that point to it, out loud.",
        "d_differentials": "Always keep two or three differentials, including the dangerous one to rule out.",
        // Patient safety
        "s_urgency": "Check the vitals early and ask yourself: is this patient unwell right now?",
        "s_stabilize": "ABCDE first — start oxygen, fluids or urgent treatment before the full workup.",
        "s_redflags": "Tell the patient the red flags you're worried about, not just ask about them.",
        "s_safetynet": "Safety-net every patient: what to watch for and when to come back urgently.",
        "s_monitor": "Plan when you'll reassess and when you'd escalate to a senior.",
        "s_disposition": "Only discharge with a safe plan, clear follow-up and someone to call.",
    ]
}

// MARK: - The notebook page

/// The paper/binding look of a notebook page.
/// A spiral-bound notebook page of skill notes: coils down the left edge,
/// ruled paper and a red margin. Text sits on the lines, with sections for
/// what went well, what to improve, and a summary.
struct NotebookPage: View {
    let content: SkillNotes

    /// Line spacing. Every block of text is a whole number of rules tall
    /// so the writing stays on the lines.
    static let rule: CGFloat = 28
    static let bodyFont = UIFont.systemFont(ofSize: 15, weight: .medium)

    private let paper = Color(hex: 0xFFFDF6)
    private let lineColor = Color(hex: 0x9DBBD6).opacity(0.55)
    private let marginColor = Color(hex: 0xE08A80)
    private let margin: CGFloat = 56      // red margin line, x position
    private let topInset: CGFloat = 18    // where the first written row starts
    private let corner: CGFloat = 8

    // MARK: Body

    var body: some View {
        ZStack(alignment: .top) {
            // A second sheet peeking out underneath.
            RoundedRectangle(cornerRadius: corner).fill(paper.opacity(0.9))
                .overlay(RoundedRectangle(cornerRadius: corner).stroke(CX.hairline, lineWidth: 1))
                .rotationEffect(.degrees(1.2)).offset(x: 3, y: 5)

            page
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: corner).fill(paper)
                        paperLines.clipShape(RoundedRectangle(cornerRadius: corner))
                    }
                )
                .overlay(RoundedRectangle(cornerRadius: corner).stroke(CX.hairline, lineWidth: 1))
                .overlay { spiral }
                .shadow(color: CX.inkFixed.opacity(0.10), radius: 10, y: 5)
        }
        .padding(.leading, 8)
    }

    // MARK: Writing

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Title: two rules tall, with the score circled in red pen.
            HStack(alignment: .bottom) {
                Text(content.skill.label).font(CX.serif(26, .bold)).foregroundStyle(CX.ink)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer()
                if let a = content.average {
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text("\(a)").font(CX.serif(22, .bold))
                        Text("/100").font(CX.label(11))
                    }
                    .foregroundStyle(CX.red)
                    .padding(.horizontal, 10).padding(.vertical, 2)
                    .background(Ellipse().stroke(CX.red, lineWidth: 1.8).rotationEffect(.degrees(-4)).padding(-3))
                }
            }
            .frame(height: Self.rule * 2 - 9, alignment: .bottom)
            .padding(.bottom, 9)

            if !content.didWell.isEmpty {
                sectionTitle("WHERE YOU DID WELL", CX.olive)
                ForEach(content.didWell, id: \.self) { point($0, icon: "checkmark", tint: CX.olive) }
            }
            if !content.improve.isEmpty {
                sectionTitle("WHERE TO IMPROVE", CX.tomato)
                ForEach(content.improve, id: \.self) { point($0, icon: "arrow.up.right", tint: CX.tomato) }
            }
            sectionTitle("SUMMARY", CX.purple)
            ForEach(content.summary, id: \.self) { point($0, icon: "circle.fill", tint: CX.ink, small: true) }

            Color.clear.frame(height: Self.rule)   // a blank line at the bottom
        }
        .padding(.top, topInset)
        .padding(.leading, margin + 10)
        .padding(.trailing, 16)
    }

    /// A section heading on its own line (a blank line above it).
    private func sectionTitle(_ text: String, _ tint: Color) -> some View {
        // Blank line, then the heading sitting on the next rule.
        Text(text).cxKicker(tint, size: 11)
            .padding(.top, Self.rule + Self.bodyFont.lineHeight - 13)
            .frame(height: Self.rule * 2, alignment: .topLeading)
    }

    /// One bullet: its text (and optional detail line) wrap on the lines.
    private func point(_ p: SkillNotes.Point, icon: String, tint: Color, small: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: small ? 5 : 11, weight: .heavy)).foregroundStyle(tint)
                .frame(width: 12)
            VStack(alignment: .leading, spacing: 0) {
                ruled(Text(p.text).font(Font(Self.bodyFont)).foregroundStyle(CX.ink))
                if let d = p.detail {
                    ruled(Text(d).font(Font(Self.bodyFont).italic()).foregroundStyle(CX.muted))
                }
            }
        }
    }

    /// Text whose line height equals the rule, so a block of N lines is N rules tall.
    private func ruled(_ t: Text) -> some View {
        let gap = Self.rule - Self.bodyFont.lineHeight
        return t.lineSpacing(gap)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, gap)
    }

    // MARK: Paper

    /// Ruled lines (starting under the title) and the red margin.
    private var paperLines: some View {
        Canvas { ctx, size in
            var y = topInset + Self.bodyFont.lineHeight + 1 + Self.rule
            var p = Path()
            while y < size.height - 6 {
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                y += Self.rule
            }
            ctx.stroke(p, with: .color(lineColor), lineWidth: 1)
            var m = Path()
            m.move(to: CGPoint(x: margin, y: 0)); m.addLine(to: CGPoint(x: margin, y: size.height))
            ctx.stroke(m, with: .color(marginColor.opacity(0.8)), lineWidth: 1.2)
        }
    }

    // MARK: Binding

    /// Holes down the left edge with wire coils wrapping round it.
    private var spiral: some View {
        GeometryReader { geo in
            let count = max(8, Int((geo.size.height - 24) / 26))
            let step = (geo.size.height - 24) / CGFloat(count)
            ZStack(alignment: .topLeading) {
                ForEach(0..<count, id: \.self) { i in
                    let y = 12 + step * (CGFloat(i) + 0.5)
                    Circle().fill(CX.cream)
                        .overlay(Circle().stroke(CX.ink.opacity(0.18), lineWidth: 1))
                        .frame(width: 10, height: 10)
                        .position(x: 18, y: y)
                    Capsule().stroke(LinearGradient(colors: [Color(hex: 0xC9C4CC), Color(hex: 0x6E6872), Color(hex: 0xB9B3BD)],
                                                    startPoint: .top, endPoint: .bottom), lineWidth: 2.6)
                        .frame(width: 30, height: 8)
                        .position(x: 6, y: y - 2)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

#if DEBUG
extension CompetencyTotals {
    /// Sample data for the `insights_demo` debug screen — never shown to players.
    static var demo: CompetencyTotals {
        var t = CompetencyTotals()
        let rows: [[Int]] = [[50, 70, 40, 80, 60], [52, 68, 48, 85, 55], [55, 75, 42, 78, 62],
                             [60, 72, 50, 88, 64], [58, 70, 45, 82, 60], [62, 74, 44, 86, 66],
                             [56, 71, 47, 80, 58], [60, 73, 46, 84, 63], [63, 75, 43, 85, 61], [64, 72, 45, 82, 61]]
        let crit: [(Competency, String, String, Int)] = [
            (.history, "h_structure", "Structure and logical flow of history", 3),
            (.history, "h_presenting", "Presenting complaint and symptom characterization", 4),
            (.history, "h_associated", "Relevant associated symptoms", 1),
            (.history, "h_findings", "Relevant positive and negative findings", 2),
            (.history, "h_background", "Past medical, medication, allergy and social history", 3),
            (.history, "h_redflags", "Red flags and essential case-specific questions", 1),
        ]
        for r in rows {
            t.add(CaseCompetencyResult(
                scores: [.history: r[0], .communication: r[1], .management: r[2], .diagnosis: r[3], .patientSafety: r[4]],
                criteria: crit.map { (competency: $0.0, id: $0.1, label: $0.2, level: $0.3) },
                notes: [.history: ["You didn't ask whether the chest pain spread to the arm or jaw."]]))
        }
        return t
    }
}
#endif
