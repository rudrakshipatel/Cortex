import SwiftUI

/// Me tab: full-width purple "Insights" button (patterned, white text, mustard
/// bulb). Tapping it pushes `InsightsView` inside the Me tab.
struct InsightsButton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Insights").font(CX.title(24)).foregroundStyle(.white)
            Text("See where you lose marks: your weakest skills, repeat mistakes and notes from every case.")
                .font(CX.body(13)).foregroundStyle(.white.opacity(0.85))
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, 22).padding(.trailing, 140).padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .leading)
        .cxTile(CX.purple, pattern: .ripples)
        .shadow(color: CX.inkFixed.opacity(0.12), radius: 10, y: 5)
        // Dr. Vix sits on the right of the bar, typing — oversized so his
        // upper body rises above the tile's top edge.
        .overlay(alignment: .bottomTrailing) {
            DoctorTyping(height: 146).offset(x: 6, y: -2)
        }
        .contentShape(Rectangle())
    }
}

/// The Insights page (opened from the Me tab): a purple header, quick stat
/// tiles, the skill pentagon (tap a skill → its notebook page) and the
/// Average Score chart.
struct InsightsView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Competency?
    /// Debug-only sample data (DebugRouter); nil = the player's real totals.
    var demo: CompetencyTotals? = nil
    private var totals: CompetencyTotals { demo ?? app.competencies }

    /// Assessed skills, best first.
    private var ranked: [(skill: Competency, avg: Double)] {
        Competency.allCases.compactMap { c in totals.average(c).map { (c, $0) } }.sorted { $0.avg > $1.avg }
    }

    var body: some View {
        AppBackground {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        hero.cxEntrance()
                        scoreTiles.cxEntrance(delay: 0.05)
                        statTiles(proxy).cxEntrance(delay: 0.05)
                        pentagonCard(proxy).cxEntrance(delay: 0.1)

                        if let c = selected {
                            // Zero-height scroll target, so the page lands a little
                            // below the status bar with its coils in view.
                            Color.clear.frame(height: 0).id("notebook")
                            NotebookPage(content: SkillNotes(c, totals))
                                .environment(\.colorScheme, .light)   // paper notebook stays paper in dark mode
                                .transition(.opacity.combined(with: .move(edge: .bottom)))
                        }

                        AverageScoreCard().cxEntrance(delay: 0.15)
                    }
                    .padding(.horizontal, 18).padding(.top, 56).padding(.bottom, 32)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .trackScreen("Insights")
    }

    private func select(_ c: Competency, _ proxy: ScrollViewProxy) {
        withAnimation(.easeInOut(duration: 0.25)) { selected = c }
        // Let the page lay out, then glide down to it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            withAnimation(.easeInOut(duration: 0.6)) { proxy.scrollTo("notebook", anchor: UnitPoint(x: 0.5, y: 0.07)) }
        }
    }

    // MARK: Header

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .bold)).foregroundStyle(CX.purple)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(.white))
            }
            .buttonStyle(.plain)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Insights").font(CX.title(34)).foregroundStyle(.white)
                    Text(heroLine).font(CX.body(14)).foregroundStyle(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.trailing, 150)   // keep the text clear of Dr. Vix
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(CX.purple, pattern: .ripples, corner: 26)
        .shadow(color: CX.purple.opacity(0.28), radius: 14, y: 7)
        // Dr. Vix typing on the right, larger than the header so he spills
        // over its top edge.
        .overlay(alignment: .bottomTrailing) {
            DoctorTyping(height: 222).offset(x: 10, y: 0)
        }
    }

    private var heroLine: String {
        let n = totals.cases
        return n == 0 ? "Your skills, mapped as you play." : "Your skills across \(n) simulator case\(n == 1 ? "" : "s")."
    }

    // MARK: Stat tiles

    private func statTiles(_ proxy: ScrollViewProxy) -> some View {
        let best = ranked.first, worst = ranked.count >= 2 ? ranked.last : nil
        return HStack(spacing: 10) {
            Button { if let b = best { select(b.skill, proxy) } } label: {
                tile(kicker: "STRONGEST", value: best?.skill.short ?? "–",
                     sub: best.map { "\(Int($0.avg.rounded())) avg" } ?? "no data yet", tone: .olive)
            }
            .buttonStyle(PressStyle()).disabled(best == nil)
            Button { if let w = worst { select(w.skill, proxy) } } label: {
                tile(kicker: "FOCUS ON", value: worst?.skill.short ?? "–",
                     sub: worst.map { "\(Int($0.avg.rounded())) avg" } ?? "no data yet", tone: .tomato)
            }
            .buttonStyle(PressStyle()).disabled(worst == nil)
        }
        .fixedSize(horizontal: false, vertical: true)   // both tiles share one height
    }

    /// Lifetime score and cases (moved here from the Me tab) — same tile as
    /// Strongest / Focus on, so the four read as one 2×2 grid.
    private var scoreTiles: some View {
        HStack(spacing: 10) {
            tile(kicker: "LIFETIME SCORE", value: "\(demo != nil ? 702 : app.lifetimeXP)", sub: "total points", tone: .mustard)
            tile(kicker: "CASES", value: "\(demo?.cases ?? app.casesFinished)", sub: "solved", tone: .blue)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(kicker: String, value: String, sub: String, tone: CXTone) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(kicker).cxKicker(tone.sub, size: 9)
            Text(value).font(CX.title(19)).foregroundStyle(tone.text)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(sub).font(CX.label(11)).foregroundStyle(tone.sub).lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(tone.fill))   // solid, no pattern
        .shadow(color: CX.inkFixed.opacity(0.12), radius: 8, y: 4)
    }

    // MARK: Pentagon card

    private func pentagonCard(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Skill Pentagon").font(CX.title(22)).foregroundStyle(CX.ink)
                Spacer()
                Text("0 → 100").font(CX.label(11)).foregroundStyle(CX.purple)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(CX.purple.opacity(0.12)))
            }
            Text(totals.cases == 0 ? "AVERAGE SCORE PER SKILL" : "AVERAGE OF \(totals.cases) CASE\(totals.cases == 1 ? "" : "S")")
                .cxKicker(CX.purple, size: 10)
            CompetencyPentagon(totals: totals, selected: selected) { select($0, proxy) }
                .padding(.top, 6)
            HStack(spacing: 6) {
                Image(systemName: totals.cases == 0 ? "stethoscope" : "hand.tap.fill")
                Text(totals.cases == 0 ? "Finish a simulator case to see your skills mapped here."
                                       : "Tap a skill to open its notes.")
            }
            .font(CX.body(13)).foregroundStyle(CX.muted)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(CX.lavender)
                .overlay(CXPattern(kind: .dots, color: CX.purple, opacity: 0.10, fadeFrom: .topTrailing)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous)))
        )
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.purple.opacity(0.3), lineWidth: 1.5))
        .shadow(color: CX.purple.opacity(0.10), radius: 10, y: 4)
    }
}

extension Competency {
    /// Short name for tight spaces (stat tiles).
    var short: String {
        switch self {
        case .history: "History"
        case .communication: "Comms"
        case .management: "Management"
        case .diagnosis: "Diagnosis"
        case .patientSafety: "Safety"
        }
    }
    /// Each skill's colour on the chart (dot, score and selected pill).
    var color: Color {
        switch self {
        case .history: CX.blue
        case .communication: CX.mustard
        case .management: CX.olive
        case .diagnosis: CX.tomato
        case .patientSafety: CX.purple
        }
    }
}

// MARK: - Pentagon (radar) chart

/// Five-axis radar chart. Each axis runs from the centre (0) to a vertex (100);
/// the red shape joins the five averages. Vertex labels are tappable.
struct CompetencyPentagon: View {
    let totals: CompetencyTotals
    var selected: Competency? = nil
    var onSelect: ((Competency) -> Void)? = nil
    @State private var grow: CGFloat = 0

    private let axes = Competency.allCases
    private var values: [Double] { axes.map { totals.average($0) ?? 0 } }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let center = CGPoint(x: size.width / 2, y: size.height * 0.53)
            let radius = min(size.width / 2 - 64, size.height / 2 - 40)
            ZStack {
                // Faint guide rings at 25 / 50 / 75.
                ForEach([0.25, 0.5, 0.75], id: \.self) { f in
                    PentagonShape(center: center, radius: radius * f)
                        .stroke(CX.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                }
                // Spokes from the centre to each vertex.
                Path { p in
                    for i in 0..<5 { p.move(to: center); p.addLine(to: Self.point(i, center, radius)) }
                }
                .stroke(CX.blue.opacity(0.55), lineWidth: 1)
                // Outer pentagon = 100.
                PentagonShape(center: center, radius: radius)
                    .stroke(CX.ink, style: StrokeStyle(lineWidth: 2, lineJoin: .round))

                if totals.cases > 0 {
                    RadarShape(center: center, radius: radius, values: values, progress: grow)
                        .fill(CX.red.opacity(0.12))
                    RadarShape(center: center, radius: radius, values: values, progress: grow)
                        .stroke(CX.red, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                    ForEach(0..<5, id: \.self) { i in
                        Circle().fill(axes[i].color)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                            .frame(width: selected == axes[i] ? 15 : 11, height: selected == axes[i] ? 15 : 11)
                            .shadow(color: axes[i].color.opacity(0.4), radius: 3)
                            .position(Self.point(i, center, radius * CGFloat(values[i] / 100) * grow))
                    }
                }

                // Vertex labels + the average for each skill (tappable).
                ForEach(0..<5, id: \.self) { i in
                    Button { onSelect?(axes[i]) } label: { label(i) }
                        .buttonStyle(PressStyle())
                        .disabled(onSelect == nil)
                        .position(labelPoint(i, center, radius))
                }
            }
        }
        .frame(height: 310)
        .onAppear { withAnimation(.spring(response: 0.8, dampingFraction: 0.8).delay(0.15)) { grow = 1 } }
    }

    private func label(_ i: Int) -> some View {
        let avg = totals.average(axes[i])
        let on = selected == axes[i]
        // Ink on mustard (like the Lifetime Score tile), white on the darker colours.
        let onText: Color = axes[i] == .communication ? CX.inkFixed : .white
        return VStack(spacing: 1) {
            Text(axes[i].label).font(CX.label(12)).foregroundStyle(on ? onText : CX.ink)
            Text(avg.map { String(Int($0.rounded())) } ?? "–")
                .font(CX.title(16)).foregroundStyle(on ? onText : (avg == nil ? CX.muted : axes[i].color))
        }
        .multilineTextAlignment(.center)
        .fixedSize()
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10).fill(on ? axes[i].color : .clear))
        .contentShape(Rectangle())
    }

    /// Labels sit just outside each vertex (above the top one, beside the sides,
    /// below the bottom two).
    private func labelPoint(_ i: Int, _ c: CGPoint, _ r: CGFloat) -> CGPoint {
        let v = Self.point(i, c, r)
        switch i {
        case 0:  return CGPoint(x: v.x, y: v.y - 26)
        case 1:  return CGPoint(x: v.x + 6, y: v.y - 32)
        case 4:  return CGPoint(x: v.x - 6, y: v.y - 32)
        default: return CGPoint(x: v.x, y: v.y + 28)
        }
    }

    /// Vertex `i` (0 = top, then clockwise) at distance `r` from the centre.
    static func point(_ i: Int, _ c: CGPoint, _ r: CGFloat) -> CGPoint {
        let a = -Double.pi / 2 + Double(i) * 2 * .pi / 5
        return CGPoint(x: c.x + r * CGFloat(cos(a)), y: c.y + r * CGFloat(sin(a)))
    }
}

private struct PentagonShape: Shape {
    let center: CGPoint
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        Path { p in
            for i in 0..<5 {
                let pt = CompetencyPentagon.point(i, center, radius)
                i == 0 ? p.move(to: pt) : p.addLine(to: pt)
            }
            p.closeSubpath()
        }
    }
}

/// The joined score points; `progress` grows it out of the centre.
private struct RadarShape: Shape {
    let center: CGPoint
    let radius: CGFloat
    let values: [Double]
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func path(in rect: CGRect) -> Path {
        Path { p in
            for (i, v) in values.enumerated() {
                let pt = CompetencyPentagon.point(i, center, radius * CGFloat(min(100, max(0, v)) / 100) * progress)
                i == 0 ? p.move(to: pt) : p.addLine(to: pt)
            }
            p.closeSubpath()
        }
    }
}
