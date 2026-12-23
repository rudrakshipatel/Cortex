import SwiftUI

// AMC Insights: average global rating, rating improvement and the personalised
// learning plan. Every number comes from AMCInsightsMath (the player's own marked
// stations); the written analysis comes from amc-insights (cached, rebuilt once
// per newly marked station, checked on the server). Time management isn't part
// of Insights; patient safety and communication sit inside Approach to patient.

extension AMCRatedStation {
    init?(_ a: AMCAttempt) {
        guard a.isMarked, let g = a.globalRating, let r = a.result else { return nil }
        let markedAt = a.endedAt ?? (r["marked_at"] as? String).flatMap(AMCAttempt.parseDate) ?? a.startedAt ?? .distantPast
        self.init(
            attemptId: a.id, stationId: a.stationId, markedAt: markedAt, global: g,
            domains: (r["domains"] as? [[String: Any]] ?? []).compactMap { d in
                guard let k = d["key"] as? String, !k.isEmpty else { return nil }
                let n = (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? AMCDomains.name(k)
                return .init(key: k, name: n, score: (d["score"] as? Int) ?? Int((d["score"] as? Double) ?? 0))
            },
            steps: (r["key_steps"] as? [[String: Any]] ?? []).compactMap { s in
                guard let t = s["text"] as? String, !t.isEmpty else { return nil }
                return .init(domain: s["domain"] as? String ?? "", text: t, observed: s["observed"] as? Bool ?? false)
            })
    }
}

/// Where the written analysis is up to.
enum AMCPlanState: Equatable { case idle, building, proLocked, outOfCredits, failed(String) }

// MARK: - Average global rating + rating improvement

struct AMCRatingTiles: View {
    let stations: [AMCRatedStation]
    private typealias M = AMCInsightsMath

    var body: some View {
        HStack(spacing: 10) { averageTile; improvementTile }
            .fixedSize(horizontal: false, vertical: true)   // both tiles as tall as the taller one
    }

    private var averageTile: some View {
        let a = M.averageGlobal(stations)
        return tile("AVG GLOBAL RATING", CX.purple,
                    value: a.map { String(format: "%.1f", $0.average) } ?? "–", unit: a == nil ? nil : "/7",
                    icon: nil,
                    sub: a.map { $0.count >= M.window ? "Your last \(M.window) stations" : "Your \($0.count) station\($0.count == 1 ? "" : "s")" }
                        ?? "No marked stations yet")
    }

    private var improvementTile: some View {
        switch M.improvement(stations) {
        case .needMore(let n):
            return tile("RATING IMPROVEMENT", CX.inkFill, value: "–", unit: nil, icon: nil,
                        sub: "Finish \(n) more station\(n == 1 ? "" : "s") to see your trend")
        case .value(let v):
            let (c, icon): (Color, String) = switch v.direction {
            case .up: (CX.olive, "arrow.up.right")
            case .down: (CX.tomato, "arrow.down.right")
            case .flat: (CX.inkFill, "arrow.right")
            }
            let shown = (v.delta * 10).rounded() / 10
            let txt = shown == 0 ? "0.0" : String(format: "%+.1f", shown)
            let sub = v.groupSize == M.window ? "Last 20 vs the 20 before"
                : "Last \(v.groupSize) vs the \(v.groupSize) before"
            return tile("RATING IMPROVEMENT", c, value: txt, unit: nil, icon: icon,
                        sub: v.direction == .flat ? "\(sub) · no real change" : sub)
        }
    }

    private func tile(_ k: String, _ c: Color, value: String, unit: String?, icon: String?, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(k).cxKicker(.white.opacity(0.8), size: 9).lineLimit(1).minimumScaleFactor(0.7)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(CX.serif(28, .bold)).foregroundStyle(.white)
                if let unit { Text(unit).font(CX.label(14)).foregroundStyle(.white.opacity(0.8)) }
                if let icon { Image(systemName: icon).font(.system(size: 15, weight: .bold)).foregroundStyle(.white) }
            }
            Text(sub).font(CX.label(11)).foregroundStyle(.white.opacity(0.85))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18).fill(c))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Personalised learning plan

struct AMCLearningPlanSection: View {
    let stats: [AMCInsightsMath.DomainStat]
    let plan: AMCLearningPlan?
    let state: AMCPlanState
    let markedCount: Int
    /// Published stations (for recommended practice).
    let stations: [AMCStation]
    let best: [String: Int]
    @ObservedObject var amc: AMCStore
    var retry: () -> Void = {}
    @State private var open: String?
    @State private var showPro = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("PERSONALISED LEARNING PLAN").cxKicker(CX.orange, size: 10)
                Text("Your Personalised Learning Plan").font(CX.title(22)).foregroundStyle(CX.ink)
                Text("Built from your \(markedCount) marked station\(markedCount == 1 ? "" : "s"). Tap a domain for your analysis.")
                    .font(CX.body(14)).foregroundStyle(CX.navySoft).fixedSize(horizontal: false, vertical: true)
            }
            if state == .building {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(CX.ink)
                    Text(plan == nil ? "Writing your analysis…" : "Updating with your latest station…")
                        .font(CX.label(12)).foregroundStyle(CX.muted)
                }
            }
            ForEach(stats, id: \.key) { s in card(s) }
        }
        .sheet(isPresented: $showPro) { GoProSheet() }
    }

    // MARK: Card

    private func card(_ s: AMCInsightsMath.DomainStat) -> some View {
        let isOpen = open == s.key
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) { open = isOpen ? nil : s.key }
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        Text(s.name).font(CX.heading(16)).foregroundStyle(CX.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if let l = s.level { levelPill(l) }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(s.average.map { String(format: "%.1f", $0) } ?? "–")
                            .font(CX.serif(30, .bold)).foregroundStyle(CX.ink)
                        Text("/7").font(CX.label(14)).foregroundStyle(CX.muted)
                        Spacer()
                        if let t = s.trend { trendChip(t) }
                    }
                    bar(s.average ?? 0)
                    Text(basis(s)).font(CX.label(12)).foregroundStyle(CX.muted)
                    HStack(spacing: 6) {
                        Text(isOpen ? "Hide analysis" : "Tap to view detailed analysis")
                            .font(CX.label(12)).foregroundStyle(CX.ink.opacity(0.75))
                        Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                            .foregroundStyle(CX.ink.opacity(0.75))
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Hides the analysis" : "Shows your detailed analysis")

            if isOpen {
                analysis(s)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(CX.card))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(isOpen ? CX.ink : CX.hairline, lineWidth: isOpen ? 1.5 : 1))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func basis(_ s: AMCInsightsMath.DomainStat) -> String {
        var t = s.count == 0 ? "Not assessed yet" : "Based on \(s.count) assessed station\(s.count == 1 ? "" : "s")"
        if s.count > 0 && s.earlyRead { t = "Early read · " + t.lowercased() }
        if s.notAttempted > 0 { t += " · not attempted in \(s.notAttempted)" }
        // The level follows recent form; say so when it reads differently from the average.
        if let c = s.current, let a = s.average, let l = s.level, l != AMCInsightsMath.Level.of(a) {
            t += " · recent form \(String(format: "%.1f", c))/7"
        }
        return t
    }

    private static func color(_ l: AMCInsightsMath.Level) -> Color {
        switch l {
        case .strong: CX.olive
        case .passing: CX.blue
        case .borderline: CX.mustard
        case .needsWork: CX.tomato
        }
    }

    private func levelPill(_ l: AMCInsightsMath.Level) -> some View {
        Text(l.rawValue.uppercased()).cxKicker(l == .borderline ? CX.inkFixed : .white, size: 9)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(Self.color(l)))
    }

    private func trendChip(_ t: AMCInsightsMath.Direction) -> some View {
        let (txt, icon, c): (String, String, Color) = switch t {
        case .up: ("Improving", "arrow.up.right", CX.olive)
        case .down: ("Slipping", "arrow.down.right", CX.tomato)
        case .flat: ("Steady", "arrow.right", CX.muted)
        }
        return Label(txt, systemImage: icon).font(CX.label(12)).foregroundStyle(c)
    }

    private func bar(_ avg: Double) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(CX.hairline)
                Capsule().fill(avg >= 4 ? CX.olive : CX.tomato).frame(width: g.size.width * min(avg, 7) / 7)
                Rectangle().fill(CX.ink).frame(width: 2).offset(x: g.size.width * 4 / 7)
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }

    // MARK: Expanded analysis

    @ViewBuilder
    private func analysis(_ s: AMCInsightsMath.DomainStat) -> some View {
        let p = plan?.domains[s.key]
        VStack(alignment: .leading, spacing: 16) {
            Rectangle().fill(CX.hairline).frame(height: 1)

            section("PERFORMANCE OVERVIEW") {
                Text(overviewLine(s)).font(CX.body(14)).foregroundStyle(CX.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let o = p?.overview, !o.isEmpty {
                    Text(o).font(CX.body(14)).foregroundStyle(CX.navySoft).fixedSize(horizontal: false, vertical: true)
                }
            }

            if let p {
                if !p.strengths.isEmpty {
                    section("YOUR STRENGTHS") {
                        ForEach(p.strengths) { x in bullet("checkmark.circle.fill", CX.olive, x.text) }
                    }
                }
                if !p.improve.isEmpty {
                    section("AREAS REQUIRING IMPROVEMENT") {
                        ForEach(Array(p.improve.enumerated()), id: \.element.id) { i, x in improveRow(i + 1, x) }
                    }
                }
            }

            recurringSection(s, p)

            if let p, !p.strategy.isEmpty {
                section("HOW TO IMPROVE") {
                    ForEach(Array(p.strategy.enumerated()), id: \.offset) { i, t in numbered(i + 1, t) }
                }
            }

            practiceSection(s, p)

            if p == nil { aiPlaceholder }
        }
    }

    private func overviewLine(_ s: AMCInsightsMath.DomainStat) -> String {
        guard let avg = s.average else {
            return "You haven't attempted this domain yet in the \(s.notAttempted) station\(s.notAttempted == 1 ? "" : "s") that marked it."
        }
        var t = "Your average is \(String(format: "%.1f", avg))/7 across \(s.count) station\(s.count == 1 ? "" : "s")"
        if let c = s.current, abs(c - avg) >= 0.3 { t += " (\(String(format: "%.1f", c)) weighting your recent stations)" }
        switch s.trend {
        case .up: t += ", and you're improving."
        case .down: t += ", and it has slipped in your recent stations."
        case .flat: t += ", and it has been steady."
        case nil: t += "."
        }
        if s.earlyRead { t += " This is an early read — it firms up as you do more stations." }
        return t
    }

    @ViewBuilder
    private func recurringSection(_ s: AMCInsightsMath.DomainStat, _ p: AMCDomainPlan?) -> some View {
        // The AI groups the same mistake across different stations (counted on the
        // server); without it, key steps missed word-for-word in 2+ stations.
        let rows: [(String, Int)] = (p?.recurring.map { ($0.text, $0.count) } ?? s.repeats.map { ($0.text, $0.count) })
        if !rows.isEmpty || s.notAttempted > 0 {
            section("YOUR RECURRING MISTAKES") {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(CX.tomato)
                        Text(r.0).font(CX.body(14)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Text("\(r.1) stations").font(CX.label(12)).foregroundStyle(CX.muted).fixedSize()
                    }
                }
                if s.notAttempted > 0 {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "minus.circle.fill").foregroundStyle(CX.tomato)
                        Text("Not attempted at all").font(CX.body(14)).foregroundStyle(CX.ink)
                        Spacer(minLength: 4)
                        Text("\(s.notAttempted) station\(s.notAttempted == 1 ? "" : "s")").font(CX.label(12)).foregroundStyle(CX.muted).fixedSize()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func practiceSection(_ s: AMCInsightsMath.DomainStat, _ p: AMCDomainPlan?) -> some View {
        let options = stations.filter(\.isPublished).map {
            AMCInsightsMath.StationOption(id: $0.id, title: $0.title, domains: $0.markedDomains,
                                          coreDomains: AMCInsightsMath.coreDomains(focus: $0.focus.rawValue))
        }
        let picks = AMCInsightsMath.recommend(domain: s.key, stations: options, best: best)
        let topics = p?.practiceTopics ?? []
        if !picks.isEmpty || !topics.isEmpty {
            section("RECOMMENDED PRACTICE") {
                ForEach(picks, id: \.id) { o in
                    if let st = stations.first(where: { $0.id == o.id }) {
                        NavigationLink { AMCStationDetail(station: st, amc: amc) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "stethoscope").foregroundStyle(CX.ink)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(st.title).font(CX.heading(14)).foregroundStyle(CX.ink).lineLimit(2)
                                    Text(best[st.id].map { "Your best: \($0)/7" } ?? "Not tried yet")
                                        .font(CX.label(11)).foregroundStyle(CX.muted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(CX.muted)
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 14).fill(CX.bgTop))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(CX.hairline))
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                if !topics.isEmpty {
                    Text(picks.isEmpty ? "Practise these station types:" : "Also practise:")
                        .font(CX.label(12)).foregroundStyle(CX.muted)
                    ForEach(topics, id: \.self) { t in bullet("circle.fill", CX.muted, t, small: true) }
                }
            }
        }
    }

    @ViewBuilder
    private var aiPlaceholder: some View {
        switch state {
        case .building:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(CX.ink)
                Text("Writing your strengths, mistakes and how to improve…").font(CX.label(12)).foregroundStyle(CX.muted)
            }
        case .proLocked:
            Button { showPro = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill").foregroundStyle(CX.onCta)
                    Text("Your strengths, recurring mistakes and how to improve are part of Curion Pro")
                        .font(CX.label(13)).foregroundStyle(CX.onCta).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .padding(12).background(RoundedRectangle(cornerRadius: 14).fill(CX.cta))
            }
            .buttonStyle(PressStyle())
        case .outOfCredits:
            Text("Top up your credits to build your detailed analysis.").font(CX.label(12)).foregroundStyle(CX.muted)
        case .failed(let e):
            HStack {
                Text(e).font(CX.label(12)).foregroundStyle(CX.muted)
                Spacer()
                Button("Try again", action: retry).font(CX.label(12)).foregroundStyle(CX.ink)
            }
        case .idle:
            Text("Your detailed analysis for this domain appears after your next marked station.")
                .font(CX.label(12)).foregroundStyle(CX.muted)
        }
    }

    // MARK: Building blocks

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).cxKicker(CX.ink.opacity(0.6), size: 10)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bullet(_ icon: String, _ c: Color, _ t: String, small: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).font(.system(size: small ? 5 : 14)).foregroundStyle(c)
                .frame(width: 16).padding(.top, small ? 7 : 1)
            Text(t).font(CX.body(14)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func numbered(_ n: Int, _ t: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)").font(CX.label(11)).foregroundStyle(CX.cream)
                .frame(width: 20, height: 20).background(Circle().fill(CX.inkFill))
            Text(t).font(CX.body(14)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func improveRow(_ n: Int, _ x: AMCDomainPlan.Improve) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Text("\(n)").font(CX.label(11)).foregroundStyle(.white)
                    .frame(width: 20, height: 20).background(Circle().fill(CX.tomato))
                Text(x.title).font(CX.heading(15)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
            }
            if !x.detail.isEmpty {
                Text(x.detail).font(CX.body(14)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
            }
            if !x.why.isEmpty { labelled("Why it matters", x.why) }
            if !x.how.isEmpty { labelled("How to improve", x.how) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(CX.orangeSoft.opacity(0.55)))
    }

    private func labelled(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(CX.label(12)).foregroundStyle(CX.orangeDark)
            Text(v).font(CX.body(14)).foregroundStyle(CX.navySoft).fixedSize(horizontal: false, vertical: true)
        }
    }
}
