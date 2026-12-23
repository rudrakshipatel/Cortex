import SwiftUI

// =============================================================================
// AMC exam mode — the station result, laid out like the AMC candidate report:
// main focus (PAA) + station title + PASS/FAIL, the domain table with reasons,
// the global-rating bar (you vs Curion average vs the pass mark of 4), key
// steps ✓/✗, the mistakes quoted back, and the ideal answer.
// Plus the detailed debrief (AMCDebriefSections.swift): Where you lost points,
// Time management & fluency, Australian clinical practice. It's written by the
// server just after marking, so it loads in while the result is already shown.
// =============================================================================

struct AMCResultView: View {
    let result: AMCResult
    /// Set when the debrief can be fetched (a real attempt, not a preview).
    var attemptId: String? = nil
    var onDone: (() -> Void)? = nil

    @State private var fetched: AMCDebrief?
    @State private var fetchedTiming: AMCTiming?
    @State private var debriefError: String?
    @State private var loadGen = 0
    private var debrief: AMCDebrief? { fetched ?? result.debrief }
    private var timing: AMCTiming? { fetchedTiming ?? result.timing }
    private let sb = SupabaseService.shared

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                hero
                globalBar
                if let u = result.unsafe { unsafeCard(u) }
                domainTable
                if !result.keySteps.isEmpty { keySteps }
                if let d = debrief { AMCLostPointsCard(result: result, debrief: d) }
                else if attemptId != nil { AMCDebriefPendingCard(error: debriefError) { loadGen += 1 } }
                if !result.mistakes.isEmpty { mistakes }
                if let d = debrief {
                    AMCTimeFluencyCard(timing: timing, debrief: d)
                    if !d.practice.isEmpty { AMCPracticeCard(debrief: d) }
                }
                if !result.idealAnswer.isEmpty { ideal }
                if let onDone {
                    Button(action: onDone) {
                        Text("Done").font(CX.heading(18)).foregroundStyle(CX.onCta).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 30)
        }
        .background(CX.bgTop.ignoresSafeArea())
        .task(id: loadGen) { await loadDebrief() }
    }

    /// Fetch the detailed debrief if it isn't in the result yet (polls while it's written).
    private func loadDebrief() async {
        guard debrief == nil, let id = attemptId else { return }
        debriefError = nil
        for _ in 0..<50 {
            if Task.isCancelled { return }
            let r = await sb.amcDebrief(attemptId: id)
            if let d = r.debrief { fetched = d; fetchedTiming = r.timing; return }
            if !r.pending { debriefError = r.error; return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
        debriefError = "It's taking longer than usual. Your score above isn't affected — try again in a minute."
    }

    // MARK: Hero

    private var hero: some View {
        let tone: CXTone = result.passed ? .olive : .tomato
        return CXToneCard(tone: tone) {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(result.discipline.label.uppercased()) · \(result.focus.label.uppercased())")
                    .cxKicker(tone.sub, size: 10)
                Text(result.stationTitle).font(CX.title(24)).foregroundStyle(tone.text)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(result.passed ? "PASS" : "FAIL").font(CX.serif(40, .bold)).foregroundStyle(tone.text)
                    Text("Global \(result.globalRating) / 7").font(CX.heading(17)).foregroundStyle(tone.sub)
                }
                if !result.summary.isEmpty {
                    Text(result.summary).font(CX.body(15)).foregroundStyle(tone.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Global rating bar

    private var globalBar: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("GLOBAL RATING").cxKicker(CX.orange, size: 10)
                GeometryReader { geo in
                    let w = geo.size.width
                    let x: (Double) -> CGFloat = { CGFloat(($0 - 1) / 6) * w }
                    ZStack(alignment: .leading) {
                        Capsule().fill(CX.hairline).frame(height: 12)
                        Capsule().fill(result.passed ? CX.olive : CX.tomato)
                            .frame(width: max(12, x(Double(result.globalRating))), height: 12)
                        marker(at: x(Double(result.passMark)), label: "Pass \(result.passMark)", color: CX.ink, above: true)
                        if let avg = result.curionAverage {
                            marker(at: x(avg), label: "Curion avg \(String(format: "%.1f", avg))", color: CX.blue, above: false)
                        }
                    }
                    .frame(height: 12).frame(maxHeight: .infinity)
                }
                .frame(height: 64)
                // The 1–7 ticks on the same scale as the bar.
                GeometryReader { geo in
                    ForEach(1...7, id: \.self) { n in
                        Text("\(n)").font(CX.label(11))
                            .foregroundStyle(n == result.globalRating ? CX.ink : CX.muted)
                            .position(x: CGFloat(n - 1) / 6 * geo.size.width, y: 8)
                    }
                }
                .frame(height: 16)
                if !result.globalReason.isEmpty {
                    Text(result.globalReason).font(CX.body(14)).foregroundStyle(CX.navySoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func marker(at x: CGFloat, label: String, color: Color, above: Bool) -> some View {
        // The 2-pt line sits exactly on the value; its label hangs above / below.
        Rectangle().fill(color).frame(width: 2, height: 22)
            .overlay(alignment: above ? .top : .bottom) {
                Text(label).font(CX.label(10)).foregroundStyle(color).fixedSize()
                    .offset(y: above ? -15 : 15)
            }
            .offset(x: x - 1)
    }

    private func unsafeCard(_ reason: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(CX.red)
            VStack(alignment: .leading, spacing: 3) {
                Text("UNSAFE PRACTICE").cxKicker(CX.red, size: 10)
                Text(reason).font(CX.body(15)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(CX.red.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(CX.red.opacity(0.35)))
    }

    // MARK: Domains

    private var domainTable: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("DOMAINS").cxKicker(CX.orange, size: 10)
                ForEach(result.domains) { d in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(d.name.isEmpty ? AMCDomains.name(d.key) : d.name).font(CX.heading(15)).foregroundStyle(CX.ink)
                            Spacer()
                            Text(d.score == 0 ? "Not attempted" : "\(d.score) / 7")
                                .font(CX.label(13)).foregroundStyle(d.score >= 4 ? CX.olive : CX.tomato)
                        }
                        HStack(spacing: 3) {
                            ForEach(1...7, id: \.self) { n in
                                Capsule().fill(n <= d.score ? (d.score >= 4 ? CX.olive : CX.tomato) : CX.hairline).frame(height: 6)
                            }
                        }
                        if !d.reason.isEmpty {
                            Text(d.reason).font(CX.body(14)).foregroundStyle(CX.navySoft)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if d.id != result.domains.last?.id { Divider() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Key steps / mistakes / ideal

    private var keySteps: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("KEY STEPS").cxKicker(CX.orange, size: 10)
                ForEach(result.keySteps) { k in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: k.observed ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(k.observed ? CX.olive : CX.tomato)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(k.text).font(CX.body(15)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
                            if !k.evidence.isEmpty {
                                Text("“\(k.evidence)”").font(CX.body(13)).italic().foregroundStyle(CX.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var mistakes: some View {
        CXCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("WHAT THE EXAMINER NOTICED").cxKicker(CX.orange, size: 10)
                ForEach(result.mistakes) { m in
                    VStack(alignment: .leading, spacing: 4) {
                        if !m.quote.isEmpty {
                            Text("You said: “\(m.quote)”").font(CX.body(14)).italic().foregroundStyle(CX.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(m.issue).font(CX.body(15)).foregroundStyle(CX.ink).fixedSize(horizontal: false, vertical: true)
                        if !m.better.isEmpty {
                            Label(m.better, systemImage: "arrow.turn.down.right")
                                .font(CX.body(14)).foregroundStyle(CX.olive).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if m.id != result.mistakes.last?.id { Divider() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var ideal: some View {
        CXToneCard(tone: .blue) {
            VStack(alignment: .leading, spacing: 8) {
                Text("IDEAL ANSWER").cxKicker(CXTone.blue.sub, size: 10)
                ForEach(Array(result.idealAnswer.enumerated()), id: \.offset) { _, p in
                    HStack(alignment: .top, spacing: 8) {
                        Text("•").foregroundStyle(CXTone.blue.text)
                        Text(p).font(CX.body(15)).foregroundStyle(CXTone.blue.text).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// True in the local DEBUG preview (no AMC backend): nothing is fetched.
enum AMCPreview {
    static var on: Bool {
        #if DEBUG
        return AMCDemo.on
        #else
        return false
        #endif
    }
}
