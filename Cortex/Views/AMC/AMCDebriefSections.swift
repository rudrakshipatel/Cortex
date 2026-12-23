import SwiftUI

// =============================================================================
// AMC exam mode — the detailed debrief sections added to the station result
// (AMCResultView), in the same cards, type and colours as the rest of it:
//   • Where you lost points — by the station's own domains, each item with a
//     severity badge, what was missed, why the examiner expects it, next time.
//   • Time management & fluency — measured time per part, unproductive pauses,
//     unused time, plus the Curion communication-fluency rating.
//   • Australian clinical practice — only the considerations relevant to this
//     station: expected, your performance, why it matters, what to improve.
// Data: result.debrief / result.timing (server; see AMCDebriefModels.swift).
// =============================================================================

// MARK: - Shared bits

private enum Tint {
    static let critical = CX.red
    static let major = Color(hex: 0xD9762B)
    static let majorText = Color.dyn(0xB25416, 0xF0954F)
    static let minor = CX.mustard
    static let minorText = Color.dyn(0x94600F, 0xE8B45E)

    static func severity(_ s: AMCSeverity) -> (fill: Color, text: Color) {
        switch s {
        case .critical: return (critical, critical)
        case .major: return (major, majorText)
        case .minor: return (minor, minorText)
        }
    }
    static func performance(_ p: AMCPerformance) -> (fill: Color, text: Color) {
        switch p {
        case .demonstrated: return (CX.olive, CX.olive)
        case .partial: return (minor, minorText)
        case .notDemonstrated: return (CX.tomato, CX.tomato)
        }
    }
    /// One colour per part of the station, in order.
    static let parts: [Color] = [CX.blue, CX.olive, CX.mustard, Color(hex: 0x8A5A9E), Color(hex: 0x3E8E86)]
}

/// Small elliptical badge (severity / performance). Never wraps or squeezes the text beside it.
private struct Pill: View {
    let text: String
    let fill: Color
    let ink: Color
    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .heavy)).kerning(0.6)
            .foregroundStyle(ink)
            .lineLimit(1)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(fill.opacity(0.14)))
            .overlay(Capsule().stroke(fill.opacity(0.55), lineWidth: 1))
            .fixedSize()
    }
}

/// "Label" + paragraph, the debrief's basic block.
private struct Labeled: View {
    let label: String
    let text: String
    var color: Color = CX.ink
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).cxKicker(CX.muted, size: 9)
            Text(text).font(CX.body(14.5)).foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Why it matters & what to do" disclosure.
private struct MoreToggle: View {
    @Binding var open: Bool
    var closed = "Why it matters & what to do"
    var body: some View {
        Button { withAnimation(.easeInOut(duration: 0.2)) { open.toggle() } } label: {
            HStack(spacing: 4) {
                Text(open ? "Show less" : closed)
                Image(systemName: "chevron.down").rotationEffect(.degrees(open ? 180 : 0))
            }
            .font(CX.label(12)).foregroundStyle(CX.blue)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

func amcClock(_ s: Double) -> String {
    let n = max(0, Int(s.rounded()))
    return "\(n / 60):\(String(format: "%02d", n % 60))"
}

// MARK: - Where you lost points

struct AMCLostPointsCard: View {
    let result: AMCResult
    let debrief: AMCDebrief

    var body: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("WHERE YOU LOST POINTS").cxKicker(CX.orange, size: 10)
                    if debrief.lostPoints.contains(where: { $0.severity == .critical }) {
                        Text("Critical = clinically significant for patient safety. It doesn't fail a station by itself — your result above does that.")
                            .font(CX.body(12.5)).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(result.domains) { d in
                    let rank: [AMCSeverity: Int] = [.critical: 0, .major: 1, .minor: 2]
                    let items = debrief.lostPoints.filter { $0.domain == d.key }.sorted { rank[$0.severity]! < rank[$1.severity]! }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(d.name.isEmpty ? AMCDomains.name(d.key) : d.name)
                                .font(CX.heading(16)).foregroundStyle(CX.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Text(d.score == 0 ? "N" : "\(d.score)/7").font(CX.label(12))
                                .foregroundStyle(d.score >= 4 ? CX.olive : CX.tomato)
                        }
                        if items.isEmpty {
                            Label(d.score >= 5 ? "Nothing lost here." : "Nothing specific itemised — see the domain note above.",
                                  systemImage: d.score >= 5 ? "checkmark.seal.fill" : "info.circle")
                                .font(CX.body(14)).foregroundStyle(d.score >= 5 ? CX.olive : CX.muted)
                        } else {
                            ForEach(items) { AMCLostPointRow(point: $0) }
                        }
                    }
                    if d.id != result.domains.last?.id { Divider() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AMCLostPointRow: View {
    let point: AMCLostPoint
    @State private var open: Bool

    init(point: AMCLostPoint) {
        self.point = point
        _open = State(initialValue: point.severity == .critical)   // the most serious are open from the start
    }

    var body: some View {
        let tint = Tint.severity(point.severity)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(point.title).font(CX.heading(15)).foregroundStyle(CX.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(point.kind.label.uppercased()).cxKicker(CX.muted, size: 9)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Pill(text: point.severity.label, fill: tint.fill, ink: tint.text)
            }
            Labeled(label: "What you missed", text: point.missed)
            if !point.evidence.isEmpty {
                Text("You said: “\(point.evidence)”").font(CX.body(13.5)).italic().foregroundStyle(CX.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if open {
                if !point.why.isEmpty { Labeled(label: "Why the examiner expects it", text: point.why) }
                if !point.nextTime.isEmpty { Labeled(label: "What to do next time", text: point.nextTime, color: CX.olive) }
            }
            if !point.why.isEmpty || !point.nextTime.isEmpty { MoreToggle(open: $open) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.fill.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(tint.fill.opacity(0.22), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(point.severity.label.capitalized): \(point.title)")
    }
}

// MARK: - Time management & fluency

struct AMCTimeFluencyCard: View {
    let timing: AMCTiming?
    let debrief: AMCDebrief

    var body: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 14) {
                Text("TIME MANAGEMENT & FLUENCY").cxKicker(CX.orange, size: 10)
                if let t = timing, t.measured {
                    timeBar(t)
                    legend(t)
                    pauses(t)
                } else {
                    Label("Detailed timing wasn't recorded for this attempt, so time per part and pauses aren't shown.",
                          systemImage: "clock.badge.questionmark")
                        .font(CX.body(14)).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
                }
                if let t = timing, t.measured, !t.limits.isEmpty {
                    ForEach(t.limits, id: \.self) {
                        Text($0).font(CX.body(12.5)).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !debrief.timeFeedback.isEmpty {
                    Labeled(label: "Time management feedback", text: debrief.timeFeedback)
                }
                Divider()
                fluency
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // One bar for the whole station: each part's productive time in its colour,
    // unproductive pauses in red, unused time empty.
    private func timeBar(_ t: AMCTiming) -> some View {
        GeometryReader { geo in
            let total = max(1, t.totalAllotted)
            let gaps = CGFloat(max(0, t.parts.count - 1)) * 3
            let w = max(1, geo.size.width - gaps)
            HStack(spacing: 3) {
                ForEach(t.parts) { p in
                    HStack(spacing: 0) {
                        Rectangle().fill(Tint.parts[p.index % Tint.parts.count])
                            .frame(width: w * p.productive / total)
                        Rectangle().fill(CX.red.opacity(0.85))
                            .frame(width: w * min(p.unproductive, p.used ?? 0) / total)
                        Rectangle().fill(CX.hairline)
                            .frame(width: w * (p.measured ? (p.unused ?? 0) : p.allotted) / total)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
        }
        .frame(height: 14)
        .accessibilityElement()
        .accessibilityLabel("Time used per part")
    }

    private func legend(_ t: AMCTiming) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(t.parts) { p in
                row(color: Tint.parts[p.index % Tint.parts.count], title: p.label,
                    sub: p.measured && p.thinking >= 1 ? "incl. \(amcClock(p.thinking)) thinking" : nil,
                    value: p.measured ? "\(amcClock(p.productive)) of \(amcClock(p.allotted))" : "Not recorded")
            }
            let n = t.unproductivePauses.count
            row(color: CX.red.opacity(0.85), title: "Unproductive pauses",
                sub: n > 0 ? "\(n) pause\(n == 1 ? "" : "s")" : nil, value: amcClock(t.unproductiveTotal))
            row(color: CX.hairline, title: "Unused time", sub: nil, value: amcClock(t.unusedTotal))
        }
    }

    private func row(color: Color, title: String, sub: String?, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(CX.body(14.5)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
                if let sub { Text(sub).font(CX.body(12)).foregroundStyle(CX.muted) }
            }
            Spacer(minLength: 8)
            Text(value).font(CX.label(13)).monospacedDigit().foregroundStyle(CX.ink).fixedSize()
        }
    }

    @ViewBuilder private func pauses(_ t: AMCTiming) -> some View {
        let list = Array(t.unproductivePauses.sorted { $0.seconds > $1.seconds }.prefix(4))
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("LONGEST PAUSES").cxKicker(CX.muted, size: 9)
                ForEach(list) { p in
                    let part = t.parts.first { $0.index == p.taskIndex }?.label ?? "Task \(p.taskIndex + 1)"
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: p.kind == "end" ? "bell.slash.fill" : "pause.circle.fill")
                            .foregroundStyle(CX.red).font(.system(size: 14))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(p.kind == "end" ? "\(amcClock(p.seconds)) silent until the bell · \(part)"
                                                 : "\(Int(p.seconds.rounded())) s · \(part), at \(amcClock(p.at))")
                                .font(CX.body(14)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
                            if !p.before.isEmpty {
                                Text("before “\(p.before)”").font(CX.body(12.5)).italic().foregroundStyle(CX.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var fluency: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("COMMUNICATION FLUENCY").cxKicker(CX.muted, size: 10)
            if let f = debrief.fluency {
                HStack(alignment: .center, spacing: 12) {
                    Text("\(f.rating)/7").font(CX.serif(28, .bold)).foregroundStyle(CX.ink)
                    HStack(spacing: 3) {
                        ForEach(1...7, id: \.self) { n in
                            Capsule().fill(n <= f.rating ? (f.rating >= 4 ? CX.olive : CX.tomato) : CX.hairline).frame(height: 6)
                        }
                    }
                }
                Text("A Curion feedback metric, not an official AMC domain. It looks at clear, professional communication — accent and first language are never marked down.")
                    .font(CX.body(12)).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
                chips
                if !f.strengths.isEmpty { bullets("Strengths", f.strengths, CX.olive) }
                if !f.improve.isEmpty { bullets("Needs improvement", f.improve, CX.tomato) }
                if !f.recommendation.isEmpty { Labeled(label: "Recommended", text: f.recommendation) }
                if !f.examples.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("FROM YOUR STATION").cxKicker(CX.muted, size: 9)
                        ForEach(Array(f.examples.enumerated()), id: \.offset) { _, e in
                            VStack(alignment: .leading, spacing: 1) {
                                Text("“\(e.quote)”").font(CX.body(14)).italic().foregroundStyle(CX.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                if !e.note.isEmpty {
                                    Text(e.note).font(CX.body(12.5)).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
            } else {
                Text("Not enough was said to assess communication fluency.")
                    .font(CX.body(14)).foregroundStyle(CX.muted)
            }
        }
    }

    /// Measured / counted indicators only — none are shown when they weren't measured.
    @ViewBuilder private var chips: some View {
        if let t = timing {
            let items: [String] = [
                t.measured ? t.wpm.map { "\($0) words / min" } : nil,
                t.voiceLines > 0 ? "\(t.fillers) filler word\(t.fillers == 1 ? "" : "s")" : nil,
                t.measured ? "\(t.unproductivePauses.filter { $0.kind != "end" }.count) long pause\(t.unproductivePauses.filter { $0.kind != "end" }.count == 1 ? "" : "s")" : nil,
                t.repeats > 0 ? "\(t.repeats) repeat\(t.repeats == 1 ? "" : "s")" : nil,
                t.typedLines > 0 ? "\(t.typedLines) typed" : nil,
            ].compactMap { $0 }
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    AMCFlowRow(items: items)
                    if t.voiceLines > 0 {
                        Text("Filler words are counted from the transcript; speech-to-text can leave some out.")
                            .font(CX.body(11.5)).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func bullets(_ title: String, _ xs: [String], _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased()).cxKicker(color, size: 9)
            ForEach(xs, id: \.self) { x in
                HStack(alignment: .top, spacing: 6) {
                    Text("•").foregroundStyle(color)
                    Text(x).font(CX.body(14.5)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Chips that wrap onto new lines.
private struct AMCFlowRow: View {
    let items: [String]
    var body: some View {
        AMCFlowLayout(spacing: 6) {
            ForEach(items, id: \.self) { s in
                Text(s).font(CX.label(12)).foregroundStyle(CX.ink)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(CX.hairline.opacity(0.6)))
            }
        }
    }
}

private struct AMCFlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { y += rowH + spacing; x = 0; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, maxW), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { y += rowH + spacing; x = bounds.minX; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}

// MARK: - Australian clinical practice

struct AMCPracticeCard: View {
    let debrief: AMCDebrief
    var body: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("AUSTRALIAN CLINICAL PRACTICE").cxKicker(CX.orange, size: 10)
                    Text("How your approach matches safe, effective practice in Australia for this patient.")
                        .font(CX.body(13)).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(debrief.practice) { AMCPracticeRow(point: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct AMCPracticeRow: View {
    let point: AMCPracticePoint
    @State private var open = false
    var body: some View {
        let tint = Tint.performance(point.performance)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: point.area.symbol)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(CX.blue)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(CX.blue.opacity(0.12)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(point.consideration).font(CX.heading(15)).foregroundStyle(CX.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(point.area.label.uppercased()).cxKicker(CX.muted, size: 9)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Pill(text: point.performance.label.uppercased(), fill: tint.fill, ink: tint.text)
            }
            Labeled(label: "Expected in Australian practice", text: point.expected)
            if open {
                if !point.why.isEmpty { Labeled(label: "Why it matters", text: point.why) }
                if !point.improve.isEmpty {
                    Labeled(label: point.performance == .demonstrated ? "Keep doing" : "What to improve",
                            text: point.improve, color: CX.olive)
                }
            }
            if !point.source.isEmpty {
                Label(point.source, systemImage: "book.closed.fill")
                    .font(CX.body(12.5)).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
            }
            if !point.why.isEmpty || !point.improve.isEmpty { MoreToggle(open: $open) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(CX.hairline.opacity(0.22)))
    }
}

// MARK: - While it's being written

struct AMCDebriefPendingCard: View {
    let error: String?
    let retry: () -> Void
    var body: some View {
        CXCard {
            HStack(alignment: .top, spacing: 12) {
                if error == nil { ProgressView().tint(CX.ink) }
                else { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(CX.tomato) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(error == nil ? "Writing your detailed debrief…" : "The detailed debrief didn't load")
                        .font(CX.heading(15)).foregroundStyle(CX.ink)
                    Text(error ?? "Where you lost points, time management & fluency, and the Australian clinical practice perspective.")
                        .font(CX.body(13)).foregroundStyle(CX.muted).fixedSize(horizontal: false, vertical: true)
                    if error != nil {
                        Button("Try again", action: retry).font(CX.label(13)).foregroundStyle(CX.blue).padding(.top, 2)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
