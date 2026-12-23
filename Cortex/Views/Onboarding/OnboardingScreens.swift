import SwiftUI

// =============================================================================
// Curion onboarding — the 16-screen goal-oriented flow (Speak-style structure,
// Curion Pokito look). Order, line by line:
//   1 Hook · 2 Welcome · 3 Country · 4 Stage · 5 Confidence · 6 Goal ·
//   7 Exam + month (exam / OSCE goals; "Other" opens a text field) ·
//   7b Start month (rotations / internship goal) ·
//   8 Goal payoff — one per goal: exam readiness chart (exam, OSCE) · weekly
//     patient bars + how-it-works (exposure) · road to day one (rotations) ·
//     page-vs-patient (retention) · mini reasoning case (practice) ·
//   9 "Theory in, clinical sense out" · 10 Specialties · 11 Patients per day ·
//   12 Shift reminder · 13 Plan ready · 14 Save your plan (skipped if signed in)
// =============================================================================

// MARK: - Answers

enum OnbGoal: String, CaseIterable, Identifiable {
    case exposure, exam, osce, rotations, retention, practice
    var id: String { rawValue }

    var title: String {
        switch self {
        case .exposure:  "Get real clinical exposure"
        case .exam:      "Pass a licensing exam"
        case .osce:      "Ace my OSCEs & finals"
        case .rotations: "Get ready for rotations / internship"
        case .retention: "Stop forgetting what I study"
        case .practice:  "Sharpen reasoning for practice"
        }
    }
    var sub: String {
        switch self {
        case .exposure:  "Hospital-style cases before (or beside) the wards"
        case .exam:      "USMLE · AMC · PLAB · NEET-PG and more"
        case .osce:      "University clinical exams"
        case .rotations: "Feel safe on day one"
        case .retention: "Turn theory into lasting clinical memory"
        case .practice:  "For working clinicians"
        }
    }
    var color: Color {
        switch self {
        case .exposure: CX.olive; case .exam: CX.tomato; case .osce: CX.blue
        case .rotations: CX.mustard; case .retention: CX.purple; case .practice: OnbPalette.grey
        }
    }
    var pattern: CXPatternKind {
        switch self {
        case .exposure: .hatch; case .exam: .rings; case .osce: .dots
        case .rotations: .waves; case .retention: .grid; case .practice: .dots
        }
    }
    /// Exam goals get the exam + month step and the readiness chart.
    var isExam: Bool { self == .exam || self == .osce }
    /// "Your road to …" for goals without an exam.
    var road: String {
        switch self {
        case .exposure: "the wards"; case .rotations: "day one"; case .retention: "lasting recall"
        case .practice: "sharper calls"; case .exam: "your exam"; case .osce: "your OSCEs"
        }
    }
}

struct OnbShift: Identifiable, Equatable {
    let hour: Int, minute: Int
    let title: String, sub: String
    let color: Color
    var id: String { title }
    var time: String { String(format: "%02d:%02d", hour, minute) }

    static let all: [OnbShift] = [
        .init(hour: 7,  minute: 45, title: "Morning round", sub: "Before lectures or clinic", color: CX.mustard),
        .init(hour: 13, minute: 0,  title: "Lunch break",   sub: "Between sessions",          color: CX.olive),
        .init(hour: 19, minute: 0,  title: "Evening ward",  sub: "After dinner",              color: CX.blue),
        .init(hour: 23, minute: 0,  title: "Night shift",   sub: "Late-night study",          color: CX.purple),
    ]
}

@MainActor
final class OnbAnswers: ObservableObject {
    @Published var country: String?
    @Published var stage: String?
    @Published var level: String?
    @Published var goal: OnbGoal?
    @Published var exam: String?
    @Published var customExam = ""
    @Published var examMonth: Int?
    @Published var examYear: Int
    @Published var notBooked = false
    @Published var specialties: [String] = []
    @Published var mixAll = true
    @Published var daily: Int?
    @Published var shift: OnbShift?
    // Rotations / internship goal
    @Published var startKind: String?
    @Published var startMonth: Int?
    @Published var startYear: Int
    @Published var started = false

    init() {
        let cal = Calendar.current
        let now = Date()
        // Default the picker to next year once the current year is nearly over.
        let y = cal.component(.year, from: now) + (cal.component(.month, from: now) >= 11 ? 1 : 0)
        examYear = y
        startYear = y
    }

    var examName: String? {
        guard let exam else { return nil }
        if exam == "Other" {
            let t = customExam.trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? nil : t
        }
        return exam
    }
    var hasExam: Bool { (goal?.isExam ?? false) && examName != nil }
    var examDate: Date? {
        guard let m = examMonth, !notBooked else { return nil }
        return Calendar.current.date(from: DateComponents(year: examYear, month: m, day: 15))
    }
    var weeksToExam: Int? {
        examDate.map { max(1, Int(($0.timeIntervalSinceNow / (7 * 86_400)).rounded(.up))) }
    }
    var monthName: String? { examMonth.map { Calendar.current.monthSymbols[$0 - 1] } }
    var monthShort: String? { examMonth.map { Calendar.current.shortMonthSymbols[$0 - 1] } }
    // Rotation / internship start
    var startDate: Date? {
        guard let m = startMonth, !started else { return nil }
        return Calendar.current.date(from: DateComponents(year: startYear, month: m, day: 1))
    }
    var weeksToStart: Int? {
        startDate.map { max(1, Int(($0.timeIntervalSinceNow / (7 * 86_400)).rounded(.up))) }
    }
    var startMonthName: String? { startMonth.map { Calendar.current.monthSymbols[$0 - 1] } }
    var startMonthShort: String? { startMonth.map { Calendar.current.shortMonthSymbols[$0 - 1] } }
    /// "rotations" / "internship" / "residency" — for copy.
    var startNoun: String {
        switch startKind {
        case "Internship / Foundation year": "internship"
        case "Residency": "residency"
        default: "rotations"
        }
    }

    /// One-line goal used on the plan + save cards.
    var goalSummary: String {
        if hasExam, let e = examName { return [e, monthName].compactMap { $0 }.joined(separator: " · ") }
        if goal == .rotations {
            let noun = startNoun.prefix(1).uppercased() + startNoun.dropFirst()
            if started { return "\(noun) · already started" }
            if let m = startMonthName { return "\(noun) · from \(m)" }
            return noun
        }
        return goal?.title ?? "Clinical exposure"
    }

    /// Cases a day used for projections before they've chosen one.
    var pace: Int { daily ?? 2 }

    #if DEBUG
    /// Matches the approved design board — used by the CX_SCREEN=onb_* routes.
    static func demo(exposure: Bool = false, goal: OnbGoal? = nil) -> OnbAnswers {
        let a = OnbAnswers()
        a.country = "India"; a.stage = "Clinical student"; a.level = "Clerk"; a.goal = goal ?? (exposure ? .exposure : .exam)
        a.exam = a.goal == .osce ? "Uni OSCE" : "PLAB 2"; a.examMonth = 4; a.examYear = 2027
        a.startKind = "Internship / Foundation year"; a.startMonth = 3; a.startYear = 2027
        a.specialties = ["Emergency", "Cardiology", "Respiratory"]; a.daily = 2; a.shift = OnbShift.all[0]
        return a
    }
    #endif
}

// MARK: - Palette + type helpers

enum OnbPalette {
    static let grey     = Color(hex: 0x8E7F86)
    static let ctaOff   = Color.dyn(0xD9CCBE, 0x3A2F3E)
    static let white    = Color.dyn(0xFFFFFF, 0x24172D)
    static let blush    = Color(hex: 0xE9B7A9)
    static let bookGrey = Color(hex: 0xB9AEB3)
}

/// Serif text where `*word*` is set in italic tomato — the design's accent word.
func onbEm(_ s: String, size: CGFloat, weight: Font.Weight = .semibold, color: Color = CX.ink) -> Text {
    var out = AttributedString()
    for (i, part) in s.components(separatedBy: "*").enumerated() {
        var a = AttributedString(part)
        if i % 2 == 1 {
            a.font = CX.serif(size, weight).italic()
            a.foregroundColor = CX.tomato
        } else {
            a.font = CX.serif(size, weight)
            a.foregroundColor = color
        }
        out += a
    }
    return Text(out)
}

private struct OnbEyebrow: View {
    let text: String
    var color: Color = CX.tomato
    var body: some View {
        Text(text.uppercased()).font(.system(size: 11.5, weight: .bold)).kerning(1.6).foregroundStyle(color)
    }
}

private struct OnbLabel: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 12, weight: .bold)).kerning(0.8).foregroundStyle(CX.muted)
    }
}

// MARK: - Motion

/// Rise-and-fade entrance, staggered by index.
private struct OnbRise: ViewModifier {
    let delay: Double
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .opacity(on ? 1 : 0)
            .offset(y: on ? 0 : 18)
            .onAppear {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.8).delay(delay)) { on = true }
            }
    }
}

/// Springy scale "pop" entrance.
private struct OnbPop: ViewModifier {
    let delay: Double
    var from: CGFloat = 0.5
    var haptic = false
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(on ? 1 : from)
            .opacity(on ? 1 : 0)
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if haptic { Feedback.accent(.soft) }
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.6)) { on = true }
                }
            }
    }
}

/// Slow endless drift for the decorative circles.
private struct OnbDrift: ViewModifier {
    var dx: CGFloat = 10, dy: CGFloat = 8, period: Double = 5
    @State private var on = false
    func body(content: Content) -> some View {
        content
            .offset(x: on ? dx : -dx, y: on ? -dy : dy)
            .onAppear { withAnimation(.easeInOut(duration: period).repeatForever(autoreverses: true)) { on = true } }
    }
}

extension View {
    fileprivate func onbRise(_ i: Int, base: Double = 0.18) -> some View { modifier(OnbRise(delay: base + Double(i) * 0.055)) }
    fileprivate func onbPop(_ delay: Double, from: CGFloat = 0.5, haptic: Bool = false) -> some View {
        modifier(OnbPop(delay: delay, from: from, haptic: haptic))
    }
    fileprivate func onbDrift(_ dx: CGFloat = 10, _ dy: CGFloat = 8, period: Double = 5) -> some View {
        modifier(OnbDrift(dx: dx, dy: dy, period: period))
    }
}


// MARK: - Shared chrome

/// Remembers the last progress value so each new screen's bar grows from it.
/// Starts at 20% so the bar opens pre-filled (user rule) and only ever grows from there.
@MainActor private enum OnbProgressMemory { static var last: Double = 0.20 }

private struct OnbProgressBar: View {
    let value: Double
    @State private var shown = OnbProgressMemory.last
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(CX.hairline)
                Capsule().fill(CX.ink).frame(width: max(6, geo.size.width * shown))
            }
        }
        .frame(height: 6)
        .onAppear {
            withAnimation(.easeOut(duration: 0.6).delay(0.1)) { shown = value }
            OnbProgressMemory.last = value
        }
    }
}

private struct OnbNav: View {
    let progress: Double
    let onBack: () -> Void
    var onSkip: (() -> Void)?
    var body: some View {
        HStack(spacing: 14) {
            Button {
                onBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(CX.ink)
                    .frame(width: 34, height: 34)
                    .background(CX.paper, in: Circle())
                    .overlay(Circle().stroke(CX.hairline, lineWidth: 1.5))
            }
            .buttonStyle(PressStyle())
            OnbProgressBar(value: progress)
            if let onSkip {
                Button("Skip", action: onSkip)
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(CX.muted)
            }
        }
        .padding(.horizontal, 22).padding(.top, 6)
    }
}

/// Dr. Vix's face in a sand circle, gently bobbing.
private struct OnbVixAvatar: View {
    var size: CGFloat = 58
    @State private var bob = false
    var body: some View {
        ZStack(alignment: .top) {
            Circle().fill(CX.sand)
            Image("DrVix").resizable().scaledToFit()
                .frame(width: size * 2.59, height: size * 2.59 * 1.5)
                .offset(y: -size * 0.24)
        }
        .frame(width: size, height: size, alignment: .top)
        .clipShape(Circle())
        .overlay(Circle().stroke(CX.ink, lineWidth: 2))
        .rotationEffect(.degrees(bob ? 4 : -4), anchor: .bottom)
        .onAppear { withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true)) { bob = true } }
    }
}

private struct BubbleNub: Shape {
    var closed = true
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.midY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        if closed { p.closeSubpath() }
        return p
    }
}

/// Dr. Vix asking the question in a speech bubble (the Speak pattern).
private struct OnbAsk: View {
    let q: String
    var sub: String?
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            OnbVixAvatar().onbPop(0.05, from: 0.6)
            VStack(alignment: .leading, spacing: 5) {
                onbEm(q, size: 19)
                    .lineSpacing(1)
                    .fixedSize(horizontal: false, vertical: true)
                if let sub {
                    Text(sub).font(.system(size: 13.5)).foregroundStyle(CX.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 15).padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CX.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
            .overlay(alignment: .topLeading) {
                ZStack {
                    BubbleNub().fill(CX.paper)
                    BubbleNub(closed: false).stroke(CX.hairline, lineWidth: 1.5)
                }
                .frame(width: 9, height: 16)
                .offset(x: -8, y: 18)
            }
            .onbPop(0.12, from: 0.85)
        }
        .padding(.horizontal, 22).padding(.top, 20)
    }
}

private struct OnbRadio: View {
    let on: Bool
    var body: some View {
        ZStack {
            Circle().fill(on ? CX.tomato : OnbPalette.white)
            Circle().stroke(on ? .clear : CX.hairline, lineWidth: 1.8)
            if on {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
            }
        }
        .frame(width: 22, height: 22)
    }
}

/// A list answer card: leading art, title + subtitle, radio on the right.
private struct OnbOption<Lead: View>: View {
    let title: String
    var sub: String? = nil
    var badge: String? = nil
    let selected: Bool
    var minHeight: CGFloat = 58
    @ViewBuilder var lead: Lead
    let action: () -> Void

    var body: some View {
        Button {
            action()
        } label: {
            HStack(spacing: 13) {
                lead
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 15.5, weight: .semibold)).foregroundStyle(CX.ink)
                        .multilineTextAlignment(.leading)
                    if sub != nil || badge != nil {
                        HStack(spacing: 6) {
                            if let sub { Text(sub).font(.system(size: 12.5)).foregroundStyle(CX.muted) }
                            if let badge {
                                Text(badge).font(.system(size: 10.5, weight: .bold)).foregroundStyle(CX.onCta)
                                    .padding(.horizontal, 7).padding(.vertical, 2)
                                    .background(CX.cta, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .fixedSize()
                            }
                        }
                        .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                OnbRadio(on: selected)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .frame(minHeight: minHeight)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(CX.ink)
                        .offset(y: selected ? 3 : 0).opacity(selected ? 1 : 0)
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(selected ? CX.sand : CX.paper)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(selected ? CX.ink : CX.hairline, lineWidth: selected ? 2 : 1.5))
            .offset(y: selected ? -1 : 0)
            .animation(.spring(response: 0.3, dampingFraction: 0.65), value: selected)
        }
        .buttonStyle(PressStyle())
    }
}

/// Small rotated print tile (colour + tone-on-tone pattern).
private struct OnbTile: View {
    let color: Color
    let pattern: CXPatternKind
    var size: CGFloat = 38
    var body: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(color)
            .overlay(CXPattern(kind: pattern, color: .white, opacity: 0.55, fadeFrom: .topTrailing)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous)))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(-6))
    }
}

private struct OnbChip: View {
    let label: String
    let on: Bool
    var icon: String? = nil
    var compact = false
    let action: () -> Void
    var body: some View {
        Button {
            action()
        } label: {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 12, weight: .bold)) }
                Text(label)
            }
            .font(.system(size: compact ? 13 : 14.5, weight: .semibold))
            .foregroundStyle(on ? CX.onCta : CX.ink)
            .padding(.horizontal, compact ? 12 : 14).padding(.vertical, compact ? 8 : 10)
            .background(on ? CX.cta : CX.paper, in: Capsule())
            .overlay(Capsule().stroke(on ? CX.cta : CX.hairline, lineWidth: 1.5))
            .scaleEffect(on ? 1.03 : 1)
            .animation(.spring(response: 0.28, dampingFraction: 0.6), value: on)
        }
        .buttonStyle(PressStyle())
    }
}

/// "Changes [case difficulty]" — what this answer drives. Bumps when it changes.
private struct OnbHint: View {
    var label = "Changes"
    let items: [String]
    let trigger: String
    @State private var bump = false
    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(CX.muted)
            ForEach(items, id: \.self) { item in
                Text(item).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(CX.ink)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(CX.creamCard, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(CX.hairline, lineWidth: 1))
            }
        }
        .scaleEffect(bump ? 1.07 : 1)
        .onChange(of: trigger) { _, _ in
            withAnimation(.spring(response: 0.22, dampingFraction: 0.45)) { bump = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { bump = false }
            }
        }
    }
}

private struct OnbCTA: View {
    let title: String
    var enabled = true
    var fill: Color = CX.cta
    var text: Color = CX.onCta
    let action: () -> Void
    var body: some View {
        Button {
            action()
        } label: {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(enabled ? text : .white)
                .frame(maxWidth: .infinity).frame(height: 56)
                .background(enabled ? fill : OnbPalette.ctaOff, in: Capsule())
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .animation(.easeOut(duration: 0.2), value: enabled)
        .padding(.horizontal, 22)
    }
}

/// One of the simulator's animated patients (blinking SVG in a web view), in a circle.
struct OnbPatientFace: View {
    let name: String
    let size: CGFloat
    var fill: Color = CX.sand
    var stroke: Color? = nil
    var speaking = false
    var body: some View {
        ZStack {
            Circle().fill(fill)
            SimAvatarWebView(htmlName: name, speaking: speaking)
                .frame(width: size * 1.5, height: size * 1.5 * 1166 / 1349)
                .offset(y: size * 0.16)
                .allowsHitTesting(false)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay { if let stroke { Circle().stroke(stroke, lineWidth: 2) } }
    }
}

/// Standard question screen: nav, Dr. Vix's question, answers, hint, CTA.
private struct OnbQuestion<Content: View>: View {
    let progress: Double
    let q: String
    var sub: String? = nil
    var hintLabel = "Changes"
    var hints: [String] = []
    var hintTrigger = ""
    var cta = "Continue"
    var ctaEnabled = true
    let onBack: () -> Void
    var onSkip: (() -> Void)?
    let onNext: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            OnbNav(progress: progress, onBack: onBack, onSkip: onSkip)
            OnbAsk(q: q, sub: sub)
            ScrollView(showsIndicators: false) {
                content
                    .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            if !hints.isEmpty {
                OnbHint(label: hintLabel, items: hints, trigger: hintTrigger).padding(.bottom, 12)
            }
            OnbCTA(title: cta, enabled: ctaEnabled, action: onNext).padding(.bottom, 10)
        }
    }
}

// MARK: - 1 · Hook — OSCE-style simulation

struct OnbHookScreen: View {
    let onStart: () -> Void
    let onSignIn: () -> Void

    @State private var cardIn = false
    @State private var secs = 462
    @State private var hr = 112
    @State private var showQ = false
    @State private var typed = 0
    @State private var speaking = false
    @State private var ticks = 0
    @State private var grade = false
    @State private var livePulse = false
    private let reply = "About an hour ago… it's crushing, going down my left arm."

    var body: some View {
        GeometryReader { geo in
            let cardH = min(392, geo.size.height * 0.47)
            ZStack(alignment: .topLeading) {
                decor(geo.size)
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        OnbWordmark(size: 24)
                        Spacer()
                        Button("Sign in", action: onSignIn)
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(CX.muted)
                    }
                    .padding(.horizontal, 26).padding(.top, 10)

                    stationCard(height: cardH)
                        .frame(height: cardH)
                        .padding(.horizontal, 26).padding(.top, 18)

                    Spacer(minLength: 16)

                    VStack(alignment: .leading, spacing: 0) {
                        OnbEyebrow(text: "OSCE-style clinical simulation")
                        onbEm("Talk to the patient.\nRun the station.\nGet *graded*.", size: geo.size.height < 700 ? 28 : 33)
                            .lineSpacing(-2)
                            .padding(.top, 10)
                        Text("AI patients you interview by voice or text, examine, investigate and treat — then an examiner-style debrief, A to F.")
                            .font(.system(size: 14.5)).foregroundStyle(CX.muted).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 12)
                    }
                    .padding(.horizontal, 26)
                    .onbRise(0, base: 0.35)

                    OnbCTA(title: "Get started", action: onStart)
                        .padding(.top, 18).padding(.bottom, 12)
                        .onbRise(1, base: 0.45)
                }
            }
        }
        .task { await play() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                withAnimation(.snappy) {
                    secs = max(0, secs - 1)
                    hr = Int.random(in: 109...116)
                }
            }
        }
        .onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { livePulse = true } }
    }

    private func play() async {
        withAnimation(.spring(response: 0.75, dampingFraction: 0.72)) { cardIn = true }
        try? await Task.sleep(for: .seconds(0.75))
        withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) { showQ = true }
        try? await Task.sleep(for: .seconds(0.7))
        speaking = true
        for i in 1...reply.count {
            typed = i
            try? await Task.sleep(for: .seconds(0.026))
        }
        speaking = false
        try? await Task.sleep(for: .seconds(0.25))
        withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { ticks = 1 }
        try? await Task.sleep(for: .seconds(0.45))
        withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { ticks = 2 }
        try? await Task.sleep(for: .seconds(0.45))
        Feedback.accent(.rigid)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.5)) { grade = true }
    }

    private func decor(_ size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Circle().fill(CX.mustard.opacity(0.9)).frame(width: 300, height: 300)
                .position(x: size.width + 60, y: 220).onbDrift(8, 10, period: 6)
            Circle().stroke(CX.blue.opacity(0.5), lineWidth: 2).frame(width: 200, height: 200)
                .position(x: size.width + 60, y: 220).onbDrift(-10, 6, period: 7)
            Circle().stroke(CX.tomato.opacity(0.35), lineWidth: 2).frame(width: 150, height: 150)
                .position(x: 15, y: 405).onbDrift(6, -8, period: 5.5)
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
    }

    private func stationCard(height: CGFloat) -> some View {
        let face = min(140, height * 0.36)
        return ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 26, style: .continuous).fill(CX.blue)
                .padding(.leading, 16).padding(.trailing, -6).padding(.top, 14).padding(.bottom, -10)
                .rotationEffect(.degrees(cardIn ? 4 : -2))

            VStack(spacing: 0) {
                HStack {
                    Text("OSCE · STATION 3").font(.system(size: 11, weight: .bold)).kerning(1.5)
                    Spacer()
                    HStack(spacing: 6) {
                        Circle().fill(CX.tomato).frame(width: 8, height: 8).opacity(livePulse ? 1 : 0.35)
                        Text(String(format: "%02d:%02d", secs / 60, secs % 60))
                            .font(.system(size: 13, weight: .bold).monospacedDigit())
                            .contentTransition(.numericText(countsDown: true))
                    }
                }
                .foregroundStyle(CX.onCta)
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(CX.cta)

                HStack(spacing: 6) {
                    vital("HR", "\(hr)", CX.tomato)
                    vital("BP", "138/86", CX.olive)
                    vital("SpO₂", "94%", CX.blue)
                    vital("RR", "22", CX.mustard)
                }
                .padding(.horizontal, 12).padding(.top, 10)

                ZStack {
                    Circle().stroke(CX.hairline, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                        .frame(width: face + 20, height: face + 20)
                    OnbPatientFace(name: "patient-5", size: face, speaking: speaking)
                    Text("LIVE").font(.system(size: 9.5, weight: .heavy)).kerning(1).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(CX.tomato, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .offset(x: face * 0.36, y: face * 0.42)
                }
                .frame(height: face + 14)
                .padding(.top, 4)

                VStack(spacing: 7) {
                    if showQ {
                        HStack {
                            Spacer(minLength: 50)
                            Text("When did the chest pain start, Mrs Rao?")
                                .font(.system(size: 12.5)).foregroundStyle(CX.onCta)
                                .padding(.horizontal, 11).padding(.vertical, 8)
                                .background(CX.cta, in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14, bottomTrailingRadius: 4, topTrailingRadius: 14, style: .continuous))
                        }
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                    if typed > 0 {
                        HStack {
                            Text(reply).font(CX.serif(12.5, .regular)).opacity(0)
                                .overlay(alignment: .topLeading) {
                                    Text(String(reply.prefix(typed))).font(CX.serif(12.5, .regular))
                                        .foregroundStyle(CX.inkFixed)
                                }
                                .padding(.horizontal, 11).padding(.vertical, 8)
                                .background(CX.mustard, in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 4, bottomTrailingRadius: 14, topTrailingRadius: 14, style: .continuous))
                            Spacer(minLength: 40)
                        }
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 14)
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: typed > 0)

                Spacer(minLength: 6)

                HStack(spacing: 6) {
                    ForEach(Array(["History", "Exam", "Ix", "Dx", "Plan"].enumerated()), id: \.offset) { i, s in
                        let done = i < ticks
                        Text(done ? "✓ \(s)" : s)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(done ? .white : CX.muted)
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                            .background(done ? CX.olive : CX.creamCard, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .scaleEffect(done ? 1 : 0.97)
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
            }
            .background(CX.paper, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(CX.ink, lineWidth: 2))

            // Examiner grade stamp.
            Text("A").font(CX.serif(26, .heavy)).foregroundStyle(.white)
                .frame(width: 62, height: 62)
                .background(CX.tomato, in: Circle())
                .overlay(Circle().stroke(CX.ink, lineWidth: 2))
                .rotationEffect(.degrees(grade ? 10 : -30))
                .scaleEffect(grade ? 1 : 2.2)
                .opacity(grade ? 1 : 0)
                .offset(x: 14, y: height * 0.38)
        }
        .offset(y: cardIn ? 0 : 60)
        .opacity(cardIn ? 1 : 0)
        .rotationEffect(.degrees(cardIn ? 0 : 5))
    }

    private func vital(_ k: String, _ v: String, _ c: Color) -> some View {
        VStack(spacing: 1) {
            Text(k).font(.system(size: 9, weight: .bold)).kerning(0.6).foregroundStyle(CX.muted)
            Text(v).font(.system(size: 14, weight: .heavy).monospacedDigit()).foregroundStyle(c)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity).padding(.vertical, 5)
        .background(OnbPalette.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(CX.hairline, lineWidth: 1))
    }
}

// MARK: - 2 · Welcome — Dr. Vix sets expectations

struct OnbWelcomeScreen: View {
    let onBack: () -> Void
    let onNext: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnbNav(progress: 0.20, onBack: onBack, onSkip: onNext)
            onbEm("Hi, I'm Dr. Vix.\nLet's build your *ward* plan.", size: 30)
                .lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24).padding(.top, 26)
                .onbRise(0, base: 0.05)

            // The airmail letter fills whatever height is left, scaled to fit.
            GeometryReader { geo in
                let s = min(geo.size.width / OnbLetterScene.w, geo.size.height / OnbLetterScene.h, 1.12)
                OnbLetterScene()
                    .scaleEffect(s)
                    .frame(width: geo.size.width, height: geo.size.height)
            }
            .padding(.top, 14)

            Text("7 quick questions · ≈ 60 seconds")
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(CX.muted)
                .frame(maxWidth: .infinity).padding(.bottom, 12)
                .onbRise(2, base: 0.5)
            OnbCTA(title: "Let's go", action: onNext).padding(.bottom, 10).onbRise(3, base: 0.5)
        }
    }
}

/// Dr. Vix's welcome letter: an airmail envelope, a "From the desk of Dr. Vix"
/// sheet in blue-ballpoint handwriting, signed in script. Laid out on a fixed
/// 393×386 canvas (the design board's coordinates) and scaled by the parent.
///
/// Motion: the envelope flies in → the letter slides up out of it → the
/// PAR AVION tag stamps on → the note writes itself → the signature is drawn.
private struct OnbLetterScene: View {
    static let w: CGFloat = 393, h: CGFloat = 386
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var arrived = false
    @State private var letterUp = false
    @State private var stamped = false
    @State private var typed = 0
    @State private var signed = false
    @State private var vixIn = false
    @State private var wave = false

    private static let ink = Color(hex: 0x24477E)          // blue ballpoint
    private static let plum = CX.inkFixed
    private static let cream = Color(hex: 0xFCF7F1)
    private static let body = "Dear future doctor,\nevery great clinician was once unsure. Ask \"why?\" as often as you like — I'll always answer."

    /// Bundled-with-iOS handwriting faces (no font files to ship).
    private static func hand(_ size: CGFloat) -> Font {
        UIFont(name: "Noteworthy-Light", size: size) != nil ? .custom("Noteworthy-Light", size: size) : .custom("Bradley Hand", size: size)
    }
    private static func script(_ size: CGFloat) -> Font {
        for n in ["SavoyeLetPlain", "Savoye LET", "SnellRoundhand"] where UIFont(name: n, size: size) != nil {
            return .custom(n, size: size)
        }
        return .system(size: size, design: .serif).italic()
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Back of the envelope.
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.clear)
                .background(AirmailStripes().clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Self.plum, lineWidth: 2))
                .frame(width: 325, height: 212)
                .offset(x: 34, y: 172)

            // The letter — slides up out of the pocket; clipped at the envelope's bottom.
            letter
                .offset(x: 52, y: letterUp ? 0 : 150)
                .frame(width: Self.w, height: 384, alignment: .topLeading)
                .clipped()

            // Front pocket: striped border with a cream inset and fold lines.
            ZStack {
                AirmailStripes().clipShape(EnvelopePocket(inset: 0))
                EnvelopePocket(inset: 9).fill(Self.cream)
                FoldLines().stroke(Self.plum.opacity(0.2), lineWidth: 1.5)
                EnvelopePocket(inset: 0).stroke(Self.plum, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
            .frame(width: 325, height: 162)
            .offset(x: 34, y: 222)

            // PAR AVION tag — stamps on.
            Text("PAR AVION · BY AIR")
                .font(.system(size: 10.5, weight: .heavy)).kerning(1.3)
                .foregroundStyle(CX.blue)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Self.cream, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(CX.blue, lineWidth: 2))
                .rotationEffect(.degrees(-6))
                .scaleEffect(stamped ? 1 : 1.7)
                .opacity(stamped ? 1 : 0)
                .offset(x: 58, y: 278)

            Text("To: you, future doctor")
                .font(Self.hand(16.5)).foregroundStyle(Self.ink)
                .offset(x: 58, y: 342)

            // A small Dr. Vix waving from the side.
            Image("vix-standing").resizable().scaledToFit()
                .frame(width: 118)
                .rotationEffect(.degrees(wave ? 7 : 3), anchor: .bottom)
                .scaleEffect(vixIn ? 1 : 0.6, anchor: .bottom)
                .opacity(vixIn ? 1 : 0)
                .offset(x: 289, y: 206)
        }
        .frame(width: Self.w, height: Self.h, alignment: .topLeading)
        .offset(y: arrived ? 0 : 70)
        .rotationEffect(.degrees(arrived ? 0 : -4))
        .opacity(arrived ? 1 : 0)
        .onAppear(perform: play)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("A note from Dr. Vix: \(Self.body)")
    }

    // MARK: Letter sheet

    private var letter: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "stethoscope")
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(CX.tomato)
                Text("From the desk of Dr. Vix")
                    .font(CX.serif(12.5, .bold)).kerning(0.5).foregroundStyle(Self.plum)
            }
            .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Self.cream)
            .overlay(alignment: .bottom) { Rectangle().fill(Color(hex: 0xE3C9A0)).frame(height: 1.5) }

            VStack(alignment: .leading, spacing: 0) {
                Text("A NOTE FROM YOUR MENTOR")
                    .font(.system(size: 10, weight: .bold)).kerning(1.4).foregroundStyle(CX.tomato)
                // Typed-out handwriting: the unwritten rest is laid out but clear, so lines never reflow.
                (Text(String(Self.body.prefix(typed))).foregroundColor(Self.ink)
                 + Text(String(Self.body.dropFirst(typed))).foregroundColor(.clear))
                    .font(Self.hand(16)).lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
                Text("— Dr. Vix")
                    .font(Self.script(36)).foregroundStyle(Self.ink)
                    .fixedSize()
                    .mask(alignment: .leading) {
                        Rectangle().scaleEffect(x: signed ? 1 : 0.001, y: 1, anchor: .leading)
                    }
                    .rotationEffect(.degrees(-4), anchor: .leading)
                    .padding(.top, 10)
            }
            .padding(.horizontal, 18).padding(.top, 11)
            Spacer(minLength: 0)
        }
        .frame(width: 289, height: 314, alignment: .top)
        .background(Color(hex: 0xFFFDF8))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Self.plum, lineWidth: 2))
    }

    // MARK: Choreography

    private func play() {
        if reduceMotion {
            arrived = true; letterUp = true; stamped = true; typed = Self.body.count; signed = true; vixIn = true
            return
        }
        withAnimation(.spring(response: 0.6, dampingFraction: 0.78).delay(0.15)) { arrived = true }
        withAnimation(.spring(response: 0.75, dampingFraction: 0.82).delay(0.55)) { letterUp = true }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.6).delay(0.6)) { vixIn = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
            Feedback.accent(.rigid)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.55)) { stamped = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { wave = true }
        }
        // Handwriting: ~95 chars over ~2.4s, then the signature is drawn.
        let total = Self.body.count
        let start = 1.25, step = 0.025
        for i in 1...total {
            DispatchQueue.main.asyncAfter(deadline: .now() + start + Double(i) * step) { typed = i }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + start + Double(total) * step + 0.15) {
            withAnimation(.easeInOut(duration: 0.8)) { signed = true }
        }
    }
}

/// Airmail border: 45° red / cream / blue / cream bands (22pt period).
private struct AirmailStripes: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0xFCF7F1)))
            let d = size.width + size.height
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.rotate(by: .degrees(45))
            var x = -d
            while x < d {
                ctx.fill(Path(CGRect(x: x, y: -d, width: 7, height: 2 * d)), with: .color(Color(hex: 0xC4432F)))
                ctx.fill(Path(CGRect(x: x + 11, y: -d, width: 7, height: 2 * d)), with: .color(Color(hex: 0x33719F)))
                x += 22
            }
        }
    }
}

/// The envelope's front pocket: a rectangle with a V notch cut into the top.
/// `inset` draws the same shape shrunk inward (for the cream panel inside the stripes).
private struct EnvelopePocket: Shape {
    var inset: CGFloat
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height, i = inset
        let notch = h * 0.57                     // depth of the V at the centre
        var p = Path()
        p.move(to: CGPoint(x: i, y: i * 1.4))
        p.addLine(to: CGPoint(x: w / 2, y: notch + i))
        p.addLine(to: CGPoint(x: w - i, y: i * 1.4))
        p.addLine(to: CGPoint(x: w - i, y: h - i - 10))
        p.addQuadCurve(to: CGPoint(x: w - i - 10, y: h - i), control: CGPoint(x: w - i, y: h - i))
        p.addLine(to: CGPoint(x: i + 10, y: h - i))
        p.addQuadCurve(to: CGPoint(x: i, y: h - i - 10), control: CGPoint(x: i, y: h - i))
        p.closeSubpath()
        return p
    }
}

private struct FoldLines: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 10, y: r.height - 10)); p.addLine(to: CGPoint(x: r.width * 0.4, y: r.height * 0.44))
        p.move(to: CGPoint(x: r.width - 10, y: r.height - 10)); p.addLine(to: CGPoint(x: r.width * 0.6, y: r.height * 0.44))
        return p
    }
}

// MARK: - 3 · Country

/// One country row: ISO code (drives the flag emoji + device-region preselect) and English name.
struct OnbCountry: Hashable {
    let code: String
    let name: String
    var flag: String {
        code == "ZZ" ? "🌍" : String(String.UnicodeScalarView(code.unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }))
    }
    /// Accent-folded name for sorting, searching and A–Z grouping ("Côte d'Ivoire" → C).
    var folded: String { name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US")) }
}

/// Every country (193 UN members + Vatican City, Palestine, Kosovo, Taiwan, Hong Kong).
private let onbAllCountries: [OnbCountry] = [
    ("AF", "Afghanistan"), ("AL", "Albania"), ("DZ", "Algeria"), ("AD", "Andorra"),
    ("AO", "Angola"), ("AG", "Antigua and Barbuda"), ("AR", "Argentina"), ("AM", "Armenia"),
    ("AU", "Australia"), ("AT", "Austria"), ("AZ", "Azerbaijan"), ("BS", "Bahamas"),
    ("BH", "Bahrain"), ("BD", "Bangladesh"), ("BB", "Barbados"), ("BY", "Belarus"),
    ("BE", "Belgium"), ("BZ", "Belize"), ("BJ", "Benin"), ("BT", "Bhutan"),
    ("BO", "Bolivia"), ("BA", "Bosnia and Herzegovina"), ("BW", "Botswana"), ("BR", "Brazil"),
    ("BN", "Brunei"), ("BG", "Bulgaria"), ("BF", "Burkina Faso"), ("BI", "Burundi"),
    ("CV", "Cabo Verde"), ("KH", "Cambodia"), ("CM", "Cameroon"), ("CA", "Canada"),
    ("CF", "Central African Republic"), ("TD", "Chad"), ("CL", "Chile"), ("CN", "China"),
    ("CO", "Colombia"), ("KM", "Comoros"), ("CG", "Congo"), ("CD", "Congo (DR)"),
    ("CR", "Costa Rica"), ("CI", "Côte d'Ivoire"), ("HR", "Croatia"), ("CU", "Cuba"),
    ("CY", "Cyprus"), ("CZ", "Czechia"), ("DK", "Denmark"), ("DJ", "Djibouti"),
    ("DM", "Dominica"), ("DO", "Dominican Republic"), ("EC", "Ecuador"), ("EG", "Egypt"),
    ("SV", "El Salvador"), ("GQ", "Equatorial Guinea"), ("ER", "Eritrea"), ("EE", "Estonia"),
    ("SZ", "Eswatini"), ("ET", "Ethiopia"), ("FJ", "Fiji"), ("FI", "Finland"),
    ("FR", "France"), ("GA", "Gabon"), ("GM", "Gambia"), ("GE", "Georgia"),
    ("DE", "Germany"), ("GH", "Ghana"), ("GR", "Greece"), ("GD", "Grenada"),
    ("GT", "Guatemala"), ("GN", "Guinea"), ("GW", "Guinea-Bissau"), ("GY", "Guyana"),
    ("HT", "Haiti"), ("HN", "Honduras"), ("HK", "Hong Kong"), ("HU", "Hungary"),
    ("IS", "Iceland"), ("IN", "India"), ("ID", "Indonesia"), ("IR", "Iran"),
    ("IQ", "Iraq"), ("IE", "Ireland"), ("IL", "Israel"), ("IT", "Italy"),
    ("JM", "Jamaica"), ("JP", "Japan"), ("JO", "Jordan"), ("KZ", "Kazakhstan"),
    ("KE", "Kenya"), ("KI", "Kiribati"), ("XK", "Kosovo"), ("KW", "Kuwait"),
    ("KG", "Kyrgyzstan"), ("LA", "Laos"), ("LV", "Latvia"), ("LB", "Lebanon"),
    ("LS", "Lesotho"), ("LR", "Liberia"), ("LY", "Libya"), ("LI", "Liechtenstein"),
    ("LT", "Lithuania"), ("LU", "Luxembourg"), ("MG", "Madagascar"), ("MW", "Malawi"),
    ("MY", "Malaysia"), ("MV", "Maldives"), ("ML", "Mali"), ("MT", "Malta"),
    ("MH", "Marshall Islands"), ("MR", "Mauritania"), ("MU", "Mauritius"), ("MX", "Mexico"),
    ("FM", "Micronesia"), ("MD", "Moldova"), ("MC", "Monaco"), ("MN", "Mongolia"),
    ("ME", "Montenegro"), ("MA", "Morocco"), ("MZ", "Mozambique"), ("MM", "Myanmar"),
    ("NA", "Namibia"), ("NR", "Nauru"), ("NP", "Nepal"), ("NL", "Netherlands"),
    ("NZ", "New Zealand"), ("NI", "Nicaragua"), ("NE", "Niger"), ("NG", "Nigeria"),
    ("KP", "North Korea"), ("MK", "North Macedonia"), ("NO", "Norway"), ("OM", "Oman"),
    ("PK", "Pakistan"), ("PW", "Palau"), ("PS", "Palestine"), ("PA", "Panama"),
    ("PG", "Papua New Guinea"), ("PY", "Paraguay"), ("PE", "Peru"), ("PH", "Philippines"),
    ("PL", "Poland"), ("PT", "Portugal"), ("QA", "Qatar"), ("RO", "Romania"),
    ("RU", "Russia"), ("RW", "Rwanda"), ("KN", "Saint Kitts and Nevis"), ("LC", "Saint Lucia"),
    ("VC", "Saint Vincent and the Grenadines"), ("WS", "Samoa"), ("SM", "San Marino"), ("ST", "São Tomé and Príncipe"),
    ("SA", "Saudi Arabia"), ("SN", "Senegal"), ("RS", "Serbia"), ("SC", "Seychelles"),
    ("SL", "Sierra Leone"), ("SG", "Singapore"), ("SK", "Slovakia"), ("SI", "Slovenia"),
    ("SB", "Solomon Islands"), ("SO", "Somalia"), ("ZA", "South Africa"), ("KR", "South Korea"),
    ("SS", "South Sudan"), ("ES", "Spain"), ("LK", "Sri Lanka"), ("SD", "Sudan"),
    ("SR", "Suriname"), ("SE", "Sweden"), ("CH", "Switzerland"), ("SY", "Syria"),
    ("TW", "Taiwan"), ("TJ", "Tajikistan"), ("TZ", "Tanzania"), ("TH", "Thailand"),
    ("TL", "Timor-Leste"), ("TG", "Togo"), ("TO", "Tonga"), ("TT", "Trinidad and Tobago"),
    ("TN", "Tunisia"), ("TR", "Turkey"), ("TM", "Turkmenistan"), ("TV", "Tuvalu"),
    ("UG", "Uganda"), ("UA", "Ukraine"), ("AE", "United Arab Emirates"), ("GB", "United Kingdom"),
    ("US", "United States"), ("UY", "Uruguay"), ("UZ", "Uzbekistan"), ("VU", "Vanuatu"),
    ("VA", "Vatican City"), ("VE", "Venezuela"), ("VN", "Vietnam"), ("YE", "Yemen"),
    ("ZM", "Zambia"), ("ZW", "Zimbabwe")
].map { OnbCountry(code: $0.0, name: $0.1) }

/// Pinned first, in this exact order (user rule): US, UK, Canada, Australia, India.
private let onbPopularCodes = ["US", "GB", "CA", "AU", "IN"]
private let onbPopular: [OnbCountry] = onbPopularCodes.compactMap { c in onbAllCountries.first { $0.code == c } }
/// Everyone else, A–Z (accent-insensitive), then "Other".
private let onbAlphabetical: [OnbCountry] = onbAllCountries
    .filter { !onbPopularCodes.contains($0.code) }
    .sorted { $0.folded < $1.folded }
private let onbOtherCountry = OnbCountry(code: "ZZ", name: "Other")

struct OnbCountryScreen: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    @State private var query = ""

    private var q: String {
        query.trimmingCharacters(in: .whitespaces)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US"))
    }

    /// Search results: names starting with the query first, then any other match.
    private var matches: [OnbCountry] {
        let all = onbPopular + onbAlphabetical + [onbOtherCountry]
        let hits = all.filter { $0.folded.contains(q) || $0.code.lowercased() == q }
        return hits.filter { $0.folded.hasPrefix(q) } + hits.filter { !$0.folded.hasPrefix(q) }
    }

    /// The A–Z list split into letter sections.
    private var sections: [(letter: String, rows: [OnbCountry])] {
        var out: [(letter: String, rows: [OnbCountry])] = []
        for c in onbAlphabetical {
            let l = String(c.folded.prefix(1)).uppercased()
            if out.last?.letter == l { out[out.count - 1].rows.append(c) } else { out.append((l, [c])) }
        }
        out.append(("", [onbOtherCountry]))
        return out
    }

    var body: some View {
        OnbQuestion(progress: 0.26, q: "Where are you studying or working?",
                    sub: "So exams, drug names and units feel familiar.",
                    hints: ["exam suggestions", "units"], hintTrigger: a.country ?? "",
                    ctaEnabled: a.country != nil,
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            LazyVStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .semibold)).foregroundStyle(CX.muted)
                    TextField("Search country", text: $query)
                        .font(.system(size: 15)).foregroundStyle(CX.ink).tint(CX.tomato)
                        .autocorrectionDisabled()
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(CX.muted)
                        }
                    }
                }
                .padding(.horizontal, 16).frame(height: 46)
                .background(CX.paper, in: Capsule())
                .overlay(Capsule().stroke(CX.hairline, lineWidth: 1.5))
                .padding(.bottom, 4)
                .onbRise(0)

                if !q.isEmpty {
                    ForEach(matches, id: \.code) { c in row(c) }
                    if matches.isEmpty {
                        Text("No match — pick “Other” and carry on.").font(.system(size: 13)).foregroundStyle(CX.muted)
                            .padding(.top, 8)
                        row(onbOtherCountry)
                    }
                } else {
                    OnbLabel(text: "Popular").padding(.top, 2).onbRise(1)
                    ForEach(Array(onbPopular.enumerated()), id: \.element.code) { i, c in row(c).onbRise(i + 2) }
                    OnbLabel(text: "All countries · A–Z").padding(.top, 14)
                    ForEach(sections, id: \.letter) { sec in
                        if !sec.letter.isEmpty {
                            Text(sec.letter)
                                .font(CX.serif(17, .bold)).foregroundStyle(CX.tomato)
                                .padding(.top, 8).padding(.leading, 4)
                        } else {
                            Rectangle().fill(CX.hairline).frame(height: 1).padding(.vertical, 8)
                        }
                        ForEach(sec.rows, id: \.code) { c in row(c) }
                    }
                }
            }
        }
        .onAppear {
            // Preselect the device's region (by ISO code, so names never need to match).
            guard a.country == nil, let code = Locale.current.region?.identifier,
                  let c = onbAllCountries.first(where: { $0.code == code }) else { return }
            a.country = c.name
        }
    }

    private func row(_ c: OnbCountry) -> some View {
        OnbOption(title: c.name, selected: a.country == c.name, minHeight: 50) {
            Text(c.flag).font(.system(size: 24)).frame(width: 30)
        } action: { a.country = c.name }
    }
}

// MARK: - 4 · Stage of training

private let onbStages: [(title: String, sub: String?, color: Color, pattern: CXPatternKind)] = [
    ("Pre-clinical student", "Years 1–2 · building the basics", CX.blue, .dots),
    ("Clinical student", "Years 3–6 · on rotations", CX.tomato, .rings),
    ("Intern / Foundation doctor", "First years on the wards", CX.olive, .hatch),
    ("Resident / Registrar", "Specialty training", CX.purple, .grid),
    ("International medical graduate", "Preparing to practise abroad", CX.mustard, .waves),
    ("Nurse, PA or allied health", nil, OnbPalette.grey, .dots),
]

struct OnbStageScreen: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    var body: some View {
        OnbQuestion(progress: 0.33, q: "First — where are you in training?",
                    sub: "So your patients are pitched at the right level.",
                    hints: ["case difficulty"], hintTrigger: a.stage ?? "",
                    ctaEnabled: a.stage != nil,
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(spacing: 9) {
                ForEach(Array(onbStages.enumerated()), id: \.offset) { i, s in
                    OnbOption(title: s.title, sub: s.sub, selected: a.stage == s.title) {
                        OnbTile(color: s.color, pattern: s.pattern)
                    } action: { a.stage = s.title }
                    .onbRise(i)
                }
            }
        }
    }
}

// MARK: - 5 · Clinical confidence

private let onbLevels: [(title: String, sub: String, tip: String)] = [
    ("Observer", "I watch more than I lead. History-taking still feels new.",
     "hints on, patients speak plainly, debrief walks through every step."),
    ("Clerk", "I can take a history but I'm unsure what to do next.",
     "hints on, patients give clearer answers, debrief explains every missed step."),
    ("Junior", "I can work up common presentations on my own.",
     "hints on request, realistic patients, debrief focuses on what you missed."),
    ("Confident", "I manage most cases — I want speed and curveballs.",
     "no hints, tougher patients with curveballs, debrief at examiner level."),
]

/// ECG trace that grows busier with each level; redraws when selected.
private struct OnbLevelIcon: View {
    let level: Int
    let selected: Bool
    @State private var draw: CGFloat = 1
    private var fill: Color { [CX.sand, Color(hex: 0xF1CF8E), CX.mustard, CX.tomato][level] }
    var body: some View {
        ZStack {
            Circle().fill(fill)
            ECGTrace(amp: 0.25 + CGFloat(level) * 0.14)
                .trim(from: 0, to: draw)
                .stroke(CX.inkFixed, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: 30, height: 20)
        }
        .frame(width: 46, height: 46)
        .onChange(of: selected) { _, on in
            guard on else { return }
            draw = 0
            withAnimation(.easeOut(duration: 0.6)) { draw = 1 }
        }
    }
}

private struct ECGTrace: Shape {
    var amp: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path()
        let mid = r.midY + r.height * 0.1
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: mid + y * r.height) }
        p.move(to: pt(0, 0))
        p.addLine(to: pt(0.25, 0))
        p.addLine(to: pt(0.33, -amp * 0.5))
        p.addLine(to: pt(0.43, amp * 0.55))
        p.addLine(to: pt(0.53, -amp * 1.25))
        p.addLine(to: pt(0.63, amp * 0.4))
        p.addLine(to: pt(0.7, 0))
        p.addLine(to: pt(1, 0))
        return p
    }
}

struct OnbLevelScreen: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    private var tip: (title: String, tip: String)? {
        onbLevels.first { $0.title == a.level }.map { ($0.title, $0.tip) }
    }
    var body: some View {
        OnbQuestion(progress: 0.40, q: "How do you feel walking onto a ward?",
                    sub: "Be honest — Dr. Vix adjusts how much he helps.",
                    hints: ["hints", "patient complexity"], hintTrigger: a.level ?? "",
                    ctaEnabled: a.level != nil,
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(spacing: 10) {
                ForEach(Array(onbLevels.enumerated()), id: \.offset) { i, l in
                    OnbOption(title: l.title, sub: l.sub, selected: a.level == l.title) {
                        OnbLevelIcon(level: i, selected: a.level == l.title)
                    } action: { a.level = l.title }
                    .onbRise(i)
                }
                if let tip {
                    HStack(spacing: 10) {
                        Image("DrVix-idea").resizable().scaledToFit().frame(width: 34)
                        (Text(tip.title).bold() + Text(" → \(tip.tip)"))
                            .font(.system(size: 13)).foregroundStyle(CX.ink).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .background(CX.creamCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.top, 6)
                    .id(tip.title)
                    .transition(.asymmetric(insertion: .scale(scale: 0.92).combined(with: .opacity), removal: .opacity))
                }
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.75), value: a.level)
        }
    }
}

// MARK: - 6 · Goal

struct OnbGoalScreen: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    var body: some View {
        OnbQuestion(progress: 0.48, q: "What brings you to Curion?",
                    sub: "Pick your main goal — you can change it later.",
                    ctaEnabled: a.goal != nil,
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(spacing: 8) {
                ForEach(Array(OnbGoal.allCases.enumerated()), id: \.element) { i, g in
                    OnbOption(title: g.title, sub: g.sub, selected: a.goal == g) {
                        OnbTile(color: g.color, pattern: g.pattern)
                    } action: {
                        a.goal = g
                        if g == .osce, a.exam == nil { a.exam = "Uni OSCE" }
                    }
                    .onbRise(i)
                }
            }
        }
    }
}

// MARK: - 7 · Exam + exam month

private let onbExamSuggestions: [(name: String, sub: String)] = [
    ("MRCP PACES", "UK · Royal College of Physicians"), ("MRCPCH Clinical", "UK · Paediatrics"),
    ("MRCS Part B", "UK · Surgery"), ("MRCOG Part 3", "UK · Obstetrics & Gynaecology"),
    ("MRCGP SCA", "UK · General practice"), ("PLAB 1", "UK · GMC"), ("FMGE / NExT", "India · NMC"),
    ("USMLE Step 1", "US · NBME"), ("COMLEX Level 2", "US · Osteopathic"), ("SMLE", "Saudi Arabia · SCFHS"),
    ("DHA / DOH / MOH", "United Arab Emirates"), ("QCHP", "Qatar"), ("KMLE", "South Korea"),
    ("NZREX Clinical", "New Zealand · MCNZ"), ("FRACP Clinical", "Australia · RACP"),
    ("MCCQE Part I", "Canada · MCC"), ("Final-year OSCE", "University"),
]

struct OnbExamScreen: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    @State private var otherMonths = false
    @FocusState private var typing: Bool

    private var exams: [String] {
        let base = ["USMLE Step 2 CK", "USMLE Step 3", "AMC Clinical", "PLAB 2", "NEET-PG", "MCCQE II", "Uni OSCE"]
        let first: [String]
        switch a.country {
        case "India": first = ["NEET-PG", "PLAB 2", "USMLE Step 2 CK"]
        case "United Kingdom", "Ireland": first = ["PLAB 2", "Uni OSCE"]
        case "United States": first = ["USMLE Step 2 CK", "USMLE Step 3"]
        case "Australia", "New Zealand": first = ["AMC Clinical"]
        case "Canada": first = ["MCCQE II"]
        default: first = []
        }
        return first + base.filter { !first.contains($0) } + ["Other"]
    }

    private var valid: Bool { a.examName != nil && (a.examMonth != nil || a.notBooked) }
    private var isOther: Bool { a.exam == "Other" }

    var body: some View {
        OnbQuestion(progress: 0.56, q: "Which exam are you sitting?",
                    sub: "We map cases to its station blueprint.",
                    hintLabel: "Sets", hints: isOther ? [] : ["station mix", "weekly pace"],
                    hintTrigger: "\(a.exam ?? "")\(a.examMonth ?? 0)",
                    ctaEnabled: valid,
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(alignment: .leading, spacing: 0) {
                SimFlowLayout(spacing: 8) {
                    ForEach(exams, id: \.self) { x in
                        OnbChip(label: x, on: a.exam == x, icon: x == "Other" && isOther ? "pencil" : nil) {
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { a.exam = x }
                            if x == "Other" { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { typing = true } }
                            else { typing = false }
                        }
                    }
                }
                .onbRise(0)

                if isOther {
                    otherEntry.padding(.top, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    OnbMonthPicker(month: $a.examMonth, year: $a.examYear, unsure: $a.notBooked, weeks: a.weeksToExam).padding(.top, 24).onbRise(1)
                }
            }
        }
    }

    private var otherEntry: some View {
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("TELL US YOUR EXAM").font(.system(size: 11.5, weight: .bold)).kerning(0.7).foregroundStyle(CX.muted)
                TextField("e.g. MRCP PACES", text: $a.customExam)
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(CX.ink).tint(CX.tomato)
                    .focused($typing)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(CX.ink).offset(y: 3)
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(CX.paper)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CX.ink, lineWidth: 2))

            let q = a.customExam.trimmingCharacters(in: .whitespaces)
            if !q.isEmpty && !otherMonths {
                let words = q.lowercased().split(separator: " ").map(String.init)
                let matches = Array(onbExamSuggestions.filter { m in
                    let n = m.name.lowercased()
                    return words.allSatisfy { w in n.contains(w) }
                }.prefix(2))
                VStack(spacing: 0) {
                    ForEach(Array(matches.enumerated()), id: \.element.name) { i, m in
                        Button {
                            Feedback.play(.buttonTapped); a.customExam = m.name; typing = false
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(m.name).font(.system(size: 14.5, weight: .bold)).foregroundStyle(CX.ink)
                                Text(m.sub).font(.system(size: 12)).foregroundStyle(CX.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(i == 0 ? CX.sand : .clear)
                        }
                        .buttonStyle(.plain)
                        Rectangle().fill(CX.hairline).frame(height: 1)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Can't find it? Use “\(q)” as typed").font(.system(size: 14.5, weight: .medium)).foregroundStyle(CX.muted)
                        Text("We'll still build OSCE-style stations").font(.system(size: 12)).foregroundStyle(CX.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .contentShape(Rectangle())
                    .onTapGesture { typing = false }
                }
                .background(CX.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
                .transition(.opacity)
            }

            if otherMonths {
                OnbMonthPicker(month: $a.examMonth, year: $a.examYear, unsure: $a.notBooked, weeks: a.weeksToExam).padding(.top, 10).transition(.opacity)
            } else {
                Button {
                    typing = false
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { otherMonths = true }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("EXAM MONTH").font(.system(size: 11.5, weight: .bold)).kerning(0.7).foregroundStyle(CX.muted)
                            Text(a.monthName.map { "\($0) \(String(a.examYear))" } ?? (a.notBooked ? "Not booked yet" : "Choose month"))
                                .font(.system(size: 15, weight: .semibold)).foregroundStyle(CX.ink)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(CX.muted)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 13)
                    .background(CX.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
                }
                .buttonStyle(PressStyle())
                .padding(.top, 6)
            }
        }
        .animation(.easeOut(duration: 0.2), value: a.customExam.isEmpty)
    }
}

/// Month grid with a year switcher, "Not booked yet", and the live countdown.
private struct OnbMonthPicker: View {
    @Binding var month: Int?
    @Binding var year: Int
    @Binding var unsure: Bool
    var label = "Which month is your exam?"
    var unsureLabel = "Not booked yet"
    var weeks: Int? = nil
    private let cal = Calendar.current
    private var thisYear: Int { cal.component(.year, from: .now) }
    private var thisMonth: Int { cal.component(.month, from: .now) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                OnbLabel(text: label)
                Spacer()
                HStack(spacing: 6) {
                    yearButton("chevron.left", enabled: year > thisYear) { year -= 1; clampMonth() }
                    Text(String(year)).font(.system(size: 13, weight: .bold)).foregroundStyle(CX.ink)
                        .contentTransition(.numericText())
                    yearButton("chevron.right", enabled: year < thisYear + 3) { year += 1 }
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(1...12, id: \.self) { m in monthCell(m) }
            }
            HStack {
                OnbChip(label: unsureLabel, on: unsure, compact: true) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                        unsure.toggle()
                        if unsure { month = nil }
                    }
                }
                Spacer()
                if let w = weeks {
                    Text("≈ \(w) weeks away").font(.system(size: 13, weight: .bold)).foregroundStyle(CX.tomato)
                        .contentTransition(.numericText())
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .padding(.top, 2)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: month)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: year)
    }

    private func clampMonth() {
        if year == thisYear, let m = month, m < thisMonth { month = nil }
    }

    private func yearButton(_ icon: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button { Feedback.play(.buttonTapped); withAnimation { action() } } label: {
            Image(systemName: icon).font(.system(size: 11, weight: .bold))
                .foregroundStyle(enabled ? CX.ink : CX.muted.opacity(0.5))
                .frame(width: 26, height: 26)
                .overlay(Circle().stroke(enabled ? CX.ink : CX.hairline, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func monthCell(_ m: Int) -> some View {
        let past = year == thisYear && m < thisMonth
        let on = month == m && !unsure
        return Button {
            month = m; unsure = false
        } label: {
            Text(cal.shortMonthSymbols[m - 1])
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(on ? CX.onCta : CX.ink)
                .frame(maxWidth: .infinity).frame(height: 46)
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(CX.tomato)
                            .offset(y: 3).opacity(on ? 1 : 0)
                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(on ? CX.cta : CX.paper)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(on ? .clear : CX.hairline, lineWidth: 1.5))
                .scaleEffect(on ? 1.04 : 1)
                .opacity(past ? 0.35 : 1)
        }
        .buttonStyle(PressStyle())
        .disabled(past)
    }
}

// MARK: - 8 · Goal payoff (exam readiness chart) / 8b (weekly patient bars)

struct OnbPayoffScreen: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    var body: some View {
        if a.hasExam { OnbExamPayoff(a: a, onBack: onBack, onNext: onNext) }
        else {
            switch a.goal {
            case .rotations: OnbRotationPayoff(a: a, onBack: onBack, onNext: onNext)
            case .retention: OnbRetentionPayoff(a: a, onBack: onBack, onNext: onNext)
            case .practice:  OnbReasoningPayoff(a: a, onBack: onBack, onNext: onNext)
            default:         OnbExposurePayoff(a: a, onBack: onBack, onNext: onNext)
            }
        }
    }
}

private struct OnbCurve: Shape {
    var p0: CGPoint, c1: CGPoint, c2: CGPoint, p1: CGPoint
    var closed = false
    func path(in r: CGRect) -> Path {
        func pt(_ u: CGPoint) -> CGPoint { CGPoint(x: r.minX + u.x * r.width, y: r.minY + u.y * r.height) }
        var p = Path()
        p.move(to: pt(p0))
        p.addCurve(to: pt(p1), control1: pt(c1), control2: pt(c2))
        if closed {
            p.addLine(to: pt(CGPoint(x: p1.x, y: 1)))
            p.addLine(to: pt(CGPoint(x: p0.x, y: 1)))
            p.closeSubpath()
        }
        return p
    }
}

private struct OnbExamPayoff: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    @State private var drawn: CGFloat = 0
    @State private var dots = false

    private var exam: String { a.examName ?? "your exam" }
    private var weeks: Int { a.weeksToExam ?? 8 }
    private var stations: Int { max(10, (weeks * 7 * a.pace) / 10 * 10) }
    private var question: String {
        if let m = a.monthName { return "By *\(m)*, you'll walk into \(exam) having run \(stations)+ stations." }
        return "In *\(weeks) weeks*, you'll walk into \(exam) having run \(stations)+ stations."
    }
    private var tag: String {
        a.monthShort.map { "\(exam) · \($0)".uppercased() } ?? exam.uppercased()
    }

    private let start = CGPoint(x: 0.02, y: 0.9)
    private let end = CGPoint(x: 0.84, y: 0.15)
    private let bookEnd = CGPoint(x: 0.84, y: 0.75)

    var body: some View {
        OnbQuestion(progress: 0.64, q: question, sub: "Based on \(a.pace) cases a day until your exam.",
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(alignment: .leading, spacing: 16) {
                chartCard.onbRise(0)
                VStack(alignment: .leading, spacing: 11) {
                    reason(CX.tomato, "\(exam)-style station types", "History, examination, counselling, ethics — timed like the real thing").onbRise(1, base: 0.9)
                    reason(CX.blue, "Marked the way examiners mark", "Data gathering · management · interpersonal skills").onbRise(2, base: 0.9)
                    reason(CX.olive, "Weak stations come back", "Missed it today? It returns until it sticks").onbRise(3, base: 0.9)
                }
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.3).delay(0.35)) { drawn = 1 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.55) {
                Feedback.accent(.soft)
                withAnimation(.spring(response: 0.4, dampingFraction: 0.55)) { dots = true }
            }
        }
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                OnbLabel(text: "Station readiness")
                Spacer()
                HStack(spacing: 10) {
                    legend(CX.tomato, "Curion")
                    legend(OnbPalette.bookGrey, "Books only")
                }
            }
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height - 14
                ZStack(alignment: .topLeading) {
                    ForEach([0.2, 0.4, 0.6, 0.8], id: \.self) { y in
                        Path { p in p.move(to: CGPoint(x: 0, y: h * y)); p.addLine(to: CGPoint(x: w, y: h * y)) }
                            .stroke(CX.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    }
                    OnbCurve(p0: start, c1: CGPoint(x: 0.25, y: 0.86), c2: CGPoint(x: 0.47, y: 0.6), p1: end, closed: true)
                        .fill(LinearGradient(colors: [CX.tomato.opacity(0.28), CX.tomato.opacity(0)], startPoint: .top, endPoint: .bottom))
                        .opacity(Double(drawn))
                        .frame(width: w, height: h)
                    OnbCurve(p0: start, c1: CGPoint(x: 0.28, y: 0.86), c2: CGPoint(x: 0.56, y: 0.8), p1: bookEnd)
                        .trim(from: 0, to: drawn)
                        .stroke(OnbPalette.bookGrey, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .frame(width: w, height: h)
                    OnbCurve(p0: start, c1: CGPoint(x: 0.25, y: 0.86), c2: CGPoint(x: 0.47, y: 0.6), p1: end)
                        .trim(from: 0, to: drawn)
                        .stroke(CX.tomato, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .frame(width: w, height: h)
                    Path { p in p.move(to: CGPoint(x: w * end.x, y: 12)); p.addLine(to: CGPoint(x: w * end.x, y: h)) }
                        .stroke(CX.ink, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    Text(tag).font(.system(size: 10.5, weight: .bold)).foregroundStyle(CX.onCta)
                        .lineLimit(1)
                        .padding(.horizontal, 10).frame(height: 20)
                        .background(CX.cta, in: Capsule())
                        .position(x: min(w - 48, w * end.x), y: 0)
                    Circle().fill(CX.tomato).frame(width: 18, height: 18)
                        .overlay(Circle().stroke(.white, lineWidth: 3))
                        .scaleEffect(dots ? 1 : 0.01)
                        .position(x: w * end.x, y: h * end.y)
                    Circle().fill(OnbPalette.bookGrey).frame(width: 12, height: 12)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .scaleEffect(dots ? 1 : 0.01)
                        .position(x: w * bookEnd.x, y: h * bookEnd.y)
                    OnbPatientFace(name: "patient-9", size: 52, stroke: CX.ink)
                        .position(x: w * 0.53, y: h * 0.42)
                        .onbPop(1.0, from: 0.3)
                    Text("Today").font(.system(size: 10)).foregroundStyle(CX.muted)
                        .position(x: 16, y: h + 8)
                    Text("Wk \(max(1, weeks / 2))").font(.system(size: 10)).foregroundStyle(CX.muted)
                        .position(x: w * 0.42, y: h + 8)
                }
            }
            .frame(height: 200)
            .padding(.top, 8)
        }
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 10)
        .background(CX.paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
    }

    private func legend(_ c: Color, _ t: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(c).frame(width: 7, height: 7)
            Text(t).font(.system(size: 11, weight: .semibold)).foregroundStyle(CX.ink)
        }
    }
}

private func reason(_ c: Color, _ title: String, _ sub: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
        Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
            .frame(width: 24, height: 24).background(c, in: Circle())
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 14.5, weight: .bold)).foregroundStyle(CX.ink)
            Text(sub).font(.system(size: 12.5)).foregroundStyle(CX.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct OnbExposurePayoff: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    @State private var grow = false

    private var weekly: [Int] { (1...8).map { $0 * 7 * a.pace } }
    private var total: Int { weekly.last ?? 0 }
    private let specialtyColors: [Color] = [CX.tomato, CX.mustard, CX.blue, CX.olive, CX.purple,
                                            OnbPalette.blush, OnbPalette.grey, Color(hex: 0xB9D0E0), Color(hex: 0xC9B27A)]
    private let specialtyShare: [CGFloat] = [22, 18, 15, 12, 10, 8, 6, 5, 4]

    var body: some View {
        OnbQuestion(progress: 0.64,
                    q: "In *8 weeks* you'll have seen \(total) patients across 9 specialties.",
                    sub: "Based on \(a.pace) patient\(a.pace == 1 ? "" : "s") a day.",
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(alignment: .leading, spacing: 14) {
                barsCard.onbRise(0)
                OnbHowCard(title: "How Curion gets you on the wards", steps: [
                    ("person.wave.2.fill", CX.blue, "Talk to the patient",
                     "AI patients answer like real ones — you take the history, OSCE-style"),
                    ("waveform.path.ecg", CX.tomato, "Examine & investigate",
                     "Order bloods, ECGs and imaging, then read the results yourself"),
                    ("checkmark.seal.fill", CX.olive, "Make the call",
                     "Diagnose, treat, refer — then an examiner-style debrief"),
                ]).onbRise(1, base: 0.6)
                spreadCard.onbRise(2, base: 0.8)
            }
        }
        .onAppear { grow = true }
    }

    private var barsCard: some View {
        let maxV = CGFloat(total)
        let rotation: CGFloat = 30
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                OnbLabel(text: "Patients you've seen")
                Spacer()
                HStack(spacing: 6) {
                    Rectangle().stroke(CX.ink, style: StrokeStyle(lineWidth: 2, dash: [4, 3])).frame(width: 18, height: 0.5)
                    Text("Typical 8-wk rotation ≈ 30").font(.system(size: 11, weight: .semibold)).foregroundStyle(CX.ink)
                }
            }
            GeometryReader { geo in
                let barArea = geo.size.height - 22 - 18
                ZStack(alignment: .bottomLeading) {
                    HStack(alignment: .bottom, spacing: 7) {
                        ForEach(Array(weekly.enumerated()), id: \.offset) { i, v in
                            let last = i == weekly.count - 1
                            VStack(spacing: 3) {
                                Text("\(v)").font(.system(size: last ? 13 : 10, weight: .heavy))
                                    .foregroundStyle(last ? CX.tomato : CX.muted)
                                    .opacity(grow ? 1 : 0)
                                UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 3, bottomTrailingRadius: 3, topTrailingRadius: 8, style: .continuous)
                                    .fill(last ? CX.tomato : OnbPalette.blush)
                                    .frame(height: grow ? barArea * CGFloat(v) / maxV : 2)
                            }
                            .frame(maxWidth: .infinity)
                            .animation(.spring(response: 0.6, dampingFraction: 0.7).delay(0.3 + Double(i) * 0.08), value: grow)
                        }
                    }
                    .padding(.bottom, 22)
                    Rectangle().fill(.clear).frame(height: 0)
                        .overlay(Rectangle().stroke(CX.ink, style: StrokeStyle(lineWidth: 2, dash: [5, 4])).frame(height: 0.5))
                        .padding(.bottom, 22 + barArea * rotation / maxV)
                    HStack(spacing: 7) {
                        ForEach(1...8, id: \.self) { w in
                            Text("Wk \(w)").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(CX.muted)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .frame(height: 190)
        }
        .padding(14)
        .background(CX.paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
    }

    private var spreadCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                OnbLabel(text: "9 specialties")
                Spacer()
                Text("vs 1–2 on a rotation").font(.system(size: 12)).foregroundStyle(CX.muted)
            }
            GeometryReader { geo in
                let total = specialtyShare.reduce(0, +)
                HStack(spacing: 0) {
                    ForEach(0..<9, id: \.self) { i in
                        Rectangle().fill(specialtyColors[i]).frame(width: geo.size.width * specialtyShare[i] / total)
                    }
                }
                .clipShape(Capsule())
                .scaleEffect(x: grow ? 1 : 0, anchor: .leading)
                .animation(.easeOut(duration: 0.9).delay(0.9), value: grow)
            }
            .frame(height: 14)
            Text("Emergency · Cardio · Resp · Gastro · Neuro · Paeds · O&G · Psych · Surgery")
                .font(.system(size: 11.5)).foregroundStyle(CX.muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(CX.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
    }
}


// MARK: - 7b · Rotations / internship — when do you start?

private let onbStartKinds = ["Clinical rotations", "Internship / Foundation year", "Residency"]

struct OnbStartScreen: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void

    private var valid: Bool { a.startKind != nil && (a.startMonth != nil || a.started) }

    var body: some View {
        OnbQuestion(progress: 0.56, q: "When do you start on the wards?",
                    sub: "We'll pace your plan so day one already feels familiar.",
                    hintLabel: "Sets", hints: ["plan timeline", "case mix"],
                    hintTrigger: "\(a.startKind ?? "")\(a.startMonth ?? 0)\(a.started)",
                    ctaEnabled: valid,
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(alignment: .leading, spacing: 0) {
                OnbLabel(text: "What's starting?").padding(.bottom, 10).onbRise(0)
                SimFlowLayout(spacing: 8) {
                    ForEach(onbStartKinds, id: \.self) { k in
                        OnbChip(label: k, on: a.startKind == k) {
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { a.startKind = k }
                        }
                    }
                }
                .onbRise(1)
                OnbMonthPicker(month: $a.startMonth, year: $a.startYear, unsure: $a.started,
                               label: "Which month do you start?", unsureLabel: "Already started",
                               weeks: a.weeksToStart)
                    .padding(.top, 24).onbRise(2)
            }
        }
        .onAppear {
            guard a.startKind == nil else { return }
            let stage = a.stage ?? ""
            a.startKind = stage.hasPrefix("Intern") ? onbStartKinds[1]
                : stage.hasPrefix("Resident") ? onbStartKinds[2] : onbStartKinds[0]
        }
    }
}

// MARK: - 8c · Payoffs for the non-exam goals

/// "How it works" card: three numbered steps with icons.
private struct OnbHowCard: View {
    let title: String
    let steps: [(icon: String, color: Color, title: String, sub: String)]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            OnbLabel(text: title)
            ForEach(Array(steps.enumerated()), id: \.offset) { i, st in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: st.icon).font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(st.color, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(st.title).font(.system(size: 14.5, weight: .bold)).foregroundStyle(CX.ink)
                        Text(st.sub).font(.system(size: 12.5)).foregroundStyle(CX.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .onbRise(i, base: 0.75)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CX.paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
    }
}

private func onbCard<C: View>(@ViewBuilder _ c: () -> C) -> some View {
    c()
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CX.paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
}

/// Rotations / internship: a week-by-week road to day one.
private struct OnbRotationPayoff: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    @State private var lit = 0

    private typealias Phase = (when: String, title: String, sub: String, color: Color, icon: String)

    private var weeks: Int? { a.weeksToStart }
    private var patients: Int { (weeks ?? 0) * 7 * a.pace }

    private var question: String {
        if a.started { return "Already on the wards? Let's make every *shift* count." }
        if let m = a.startMonthName { return "By *\(m)*, you'll start your \(a.startNoun) with \(patients)+ patients behind you." }
        return "Walk into your \(a.startNoun) on day one *already ready*."
    }
    private var sub: String {
        a.started ? "\(a.pace) patient\(a.pace == 1 ? "" : "s") a day, alongside your \(a.startNoun)."
                  : "Based on \(a.pace) patient\(a.pace == 1 ? "" : "s") a day until you start."
    }

    private func span(_ lo: Int, _ hi: Int) -> String { lo >= hi ? "Week \(lo)" : "Weeks \(lo)–\(hi)" }

    private var phases: [Phase] {
        if a.started {
            return [
                ("Before a shift", "Rehearse the common calls", "Ten minutes on the patients you're likely to meet", CX.tomato, "sunrise.fill"),
                ("After a shift", "Replay what you saw", "Run a similar case and compare with a senior", CX.blue, "arrow.counterclockwise"),
                ("Every week", "Close the gaps", "Your debriefs show exactly what to revisit", CX.purple, "scope"),
                ("End of rotation", "Signed off with confidence", "And a log of every patient you managed", CX.mustard, "flag.checkered"),
            ]
        }
        let w = weeks ?? 8
        let (l1, l2, l3): (String, String, String)
        if w < 3 { (l1, l2, l3) = ("Now", "Next", "Final days") }
        else {
            let p1 = max(1, w / 3), p2 = max(p1 + 1, (2 * w) / 3)
            (l1, l2, l3) = (span(1, p1), span(p1 + 1, p2), span(p2 + 1, w))
        }
        let day = [a.startMonthShort, String(a.startYear)].compactMap { $0 }.joined(separator: " ")
        return [
            (l1, "The basics, on repeat", "Clerking, examining, presenting to a senior", CX.blue, "stethoscope"),
            (l2, "The calls you'll get", "Chest pain · breathless · sepsis · falls · low sodium", CX.tomato, "phone.fill"),
            (l3, "On-call confidence", "Prescribing, escalating, handover in SBAR", CX.purple, "moon.stars.fill"),
            ("Day one · \(day)", "\(patients) patients already behind you", "The ward will feel like somewhere you've been", CX.mustard, "flag.fill"),
        ]
    }

    var body: some View {
        OnbQuestion(progress: 0.64, q: question, sub: sub, onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(alignment: .leading, spacing: 16) {
                onbCard {
                    VStack(alignment: .leading, spacing: 0) {
                        OnbLabel(text: a.started ? "Your rotation, levelled up" : "Your road to day one").padding(.bottom, 14)
                        ForEach(Array(phases.enumerated()), id: \.offset) { i, ph in
                            phaseRow(ph, index: i, last: i == phases.count - 1)
                        }
                    }
                }
                .onbRise(0)
                VStack(alignment: .leading, spacing: 11) {
                    reason(CX.olive, "Do the jobs, not just the reading", "Clerk, order tests, prescribe, refer and discharge — like a real shift").onbRise(1, base: 1.4)
                    reason(CX.blue, "A senior's debrief, every time", "See what you'd have missed before it's a real patient").onbRise(2, base: 1.4)
                }
            }
        }
        .onAppear {
            for i in 1...4 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25 + Double(i) * 0.28) {
                    if i == 4 { Feedback.accent(.soft) }
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) { lit = i }
                }
            }
        }
    }

    private func phaseRow(_ ph: Phase, index i: Int, last: Bool) -> some View {
        let on = lit > i
        return HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Image(systemName: ph.icon).font(.system(size: last ? 14 : 12, weight: .bold))
                    .foregroundStyle(on ? .white : CX.muted)
                    .frame(width: last ? 36 : 32, height: last ? 36 : 32)
                    .background(on ? ph.color : CX.hairline, in: Circle())
                    .overlay(Circle().stroke(last && on ? CX.ink : .clear, lineWidth: 2))
                    .scaleEffect(on ? 1 : 0.8)
                if !last {
                    Capsule().fill(CX.hairline).frame(width: 3)
                        .overlay(alignment: .top) {
                            Capsule().fill(ph.color.opacity(0.6)).frame(width: 3)
                                .scaleEffect(x: 1, y: lit > i + 1 ? 1 : 0, anchor: .top)
                        }
                        .frame(minHeight: 26)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(ph.when.uppercased()).font(.system(size: 10.5, weight: .heavy)).kerning(0.8)
                    .foregroundStyle(on ? ph.color : CX.muted)
                Text(ph.title).font(.system(size: last ? 16 : 14.5, weight: .bold)).foregroundStyle(CX.ink)
                Text(ph.sub).font(.system(size: 12.5)).foregroundStyle(CX.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, last ? 0 : 12)
            .opacity(on ? 1 : 0.45)
        }
    }
}

/// "Stop forgetting": a page fades in a week, a patient doesn't.
private struct OnbRetentionPayoff: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    @State private var later = false

    var body: some View {
        OnbQuestion(progress: 0.64, q: "Read it, and it fades. *Treat* it, and it stays.",
                    sub: "Why a patient sticks better than a page.",
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(alignment: .leading, spacing: 16) {
                onbCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            OnbLabel(text: "Learning phaeochromocytoma")
                            Spacer()
                            Text(later ? "1 week later" : "Today")
                                .font(.system(size: 11, weight: .heavy)).foregroundStyle(CX.onCta)
                                .padding(.horizontal, 10).frame(height: 22)
                                .background(later ? CX.tomato : CX.cta, in: Capsule())
                                .contentTransition(.numericText())
                        }
                        HStack(alignment: .top, spacing: 10) {
                            pageCard
                            patientCard
                        }
                    }
                }
                .onbRise(0)

                HStack(spacing: 12) {
                    Text("\(a.pace * 28)")
                        .font(CX.serif(30, .bold)).foregroundStyle(CX.purple)
                    Text("conditions you'll have *met* as patients — not just read about — in your first month")
                        .font(.system(size: 13.5)).foregroundStyle(CX.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(CX.purple.opacity(0.1), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .onbRise(1, base: 0.6)

                VStack(alignment: .leading, spacing: 11) {
                    reason(CX.purple, "Every disease becomes a patient you met", "Faces and stories stick far better than bullet points").onbRise(2, base: 0.8)
                    reason(CX.tomato, "You decide, so you have to recall", "Pulling the answer out of memory is what makes it stay").onbRise(3, base: 0.8)
                    reason(CX.olive, "Debriefs show exactly what you missed", "Revisit the gaps — not the whole textbook").onbRise(4, base: 0.8)
                }
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                Feedback.accent(.soft)
                withAnimation(.easeInOut(duration: 0.9)) { later = true }
            }
        }
    }

    private var pageCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("A page", systemImage: "doc.text").font(.system(size: 11, weight: .heavy)).foregroundStyle(CX.muted)
            VStack(alignment: .leading, spacing: 4) {
                Text("Phaeochromocytoma").font(.system(size: 13, weight: .bold)).foregroundStyle(CX.ink)
                Text("Catecholamine-secreting adrenal tumour. Triad: headache, sweating, palpitations. Ix: plasma metanephrines.")
                    .font(.system(size: 11.5)).foregroundStyle(CX.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .opacity(later ? 0.16 : 1)
            .blur(radius: later ? 2 : 0)
            Spacer(minLength: 0)
            Text(later ? "Fuzzy already" : "Read once")
                .font(.system(size: 11, weight: .bold)).foregroundStyle(CX.muted)
        }
        .padding(11)
        .frame(maxWidth: .infinity, minHeight: 176, alignment: .topLeading)
        .background(OnbPalette.bookGrey.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var patientCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("A patient", systemImage: "person.fill").font(.system(size: 11, weight: .heavy)).foregroundStyle(CX.tomato)
            HStack(spacing: 8) {
                OnbPatientFace(name: "patient-5", size: 42, fill: OnbPalette.white, stroke: CX.ink)
                Text("Mrs Rao, 42").font(.system(size: 13, weight: .bold)).foregroundStyle(CX.ink)
            }
            Text("Pounding headaches, drenched in sweat. BP 210/120 in clinic.")
                .font(.system(size: 11.5)).foregroundStyle(CX.ink)
                .fixedSize(horizontal: false, vertical: true)
            Text("✓ You ordered metanephrines").font(.system(size: 11, weight: .bold)).foregroundStyle(CX.olive)
            Spacer(minLength: 0)
            Text(later ? "You still remember her" : "Solved it yourself")
                .font(.system(size: 11, weight: .bold)).foregroundStyle(later ? CX.tomato : CX.muted)
        }
        .padding(11)
        .frame(maxWidth: .infinity, minHeight: 176, alignment: .topLeading)
        .background(CX.sand, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(later ? CX.ink : .clear, lineWidth: 2))
        .scaleEffect(later ? 1.03 : 1)
    }
}

/// "Sharpen reasoning": a mini case where Dr. Vix catches the gap in your differential.
private struct OnbReasoningPayoff: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    @State private var shown = 0          // 0…3 differential chips
    @State private var hint = false
    @State private var caught = false
    @State private var debrief = false

    private let ddx = ["Heart failure", "Pneumonia", "COPD flare"]

    var body: some View {
        OnbQuestion(progress: 0.64, q: "Think like a *senior* — sharper calls, fewer misses.",
                    sub: "Real presentations, then a senior's debrief on your reasoning.",
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(alignment: .leading, spacing: 16) {
                onbCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            OnbPatientFace(name: "patient-9", size: 44, stroke: CX.ink)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Mr Okafor, 58 · A&E").font(.system(size: 14.5, weight: .bold)).foregroundStyle(CX.ink)
                                Text("Breathless since yesterday. Hip replacement 10 days ago.")
                                    .font(.system(size: 12.5)).foregroundStyle(CX.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        OnbLabel(text: "Your differential")
                        SimFlowLayout(spacing: 7) {
                            ForEach(Array(ddx.enumerated()), id: \.offset) { i, d in
                                ddxChip(d, highlight: false).opacity(shown > i ? 1 : 0).scaleEffect(shown > i ? 1 : 0.6)
                            }
                            ddxChip("+ Pulmonary embolism", highlight: true)
                                .opacity(caught ? 1 : 0).scaleEffect(caught ? 1 : 0.4)
                        }
                        HStack(alignment: .top, spacing: 8) {
                            OnbVixAvatar(size: 30)
                            Text("Recent surgery and sudden breathlessness — what's missing?")
                                .font(.system(size: 12.5, weight: .medium)).foregroundStyle(CX.ink)
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(CX.sand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .opacity(hint ? 1 : 0).offset(y: hint ? 0 : 8)
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(CX.olive)
                            (Text("Debrief: ").bold() + Text("all 4 key diagnoses — senior-level reasoning"))
                                .font(.system(size: 12.5)).foregroundStyle(CX.ink)
                        }
                        .opacity(debrief ? 1 : 0)
                    }
                }
                .onbRise(0)

                HStack(spacing: 12) {
                    Text("≈\(a.pace * 30 * 5)")
                        .font(CX.serif(28, .bold)).foregroundStyle(CX.blue)
                    Text("clinical decisions a month — every one debriefed")
                        .font(.system(size: 13.5)).foregroundStyle(CX.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(CX.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .onbRise(1, base: 0.5)

                VStack(alignment: .leading, spacing: 11) {
                    reason(CX.blue, "Messy, real presentations", "Not tidy textbook vignettes").onbRise(2, base: 0.7)
                    reason(CX.tomato, "Catch the miss before it's a real patient", "Dr. Vix nudges when your differential has a gap").onbRise(3, base: 0.7)
                    reason(CX.olive, "Reasoning you practise is reasoning you keep", "Ten minutes a case keeps it sharp between shifts").onbRise(4, base: 0.7)
                }
            }
        }
        .onAppear(perform: play)
    }

    private func ddxChip(_ t: String, highlight: Bool) -> some View {
        Text(t).font(.system(size: 12.5, weight: .bold))
            .foregroundStyle(highlight ? CX.tomato : CX.ink)
            .padding(.horizontal, 10).frame(height: 28)
            .background(highlight ? CX.tomato.opacity(0.1) : CX.sand, in: Capsule())
            .overlay(Capsule().stroke(highlight ? CX.tomato : .clear, lineWidth: 1.5))
    }

    private func play() {
        for i in 1...3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 + Double(i) * 0.35) {
                withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { shown = i }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { hint = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            Feedback.accent(.medium)
            withAnimation(.spring(response: 0.4, dampingFraction: 0.55)) { caught = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) {
            withAnimation(.easeOut(duration: 0.4)) { debrief = true }
        }
    }
}

// MARK: - 9 · "Theory in. Clinical sense out."

struct OnbWhyScreen: View {
    let onNext: () -> Void
    @State private var active = 0
    private let steps: [(String, String, String)] = [
        ("01", "Meet your patient", "Every case is a person, not a vignette"),
        ("02", "Work it up", "History, exam, bloods, imaging — you choose"),
        ("03", "Make the call", "Diagnosis and management, under time"),
        ("04", "Debrief", "See what an expert would have done"),
    ]
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                CX.blue.ignoresSafeArea()
                Circle().fill(CX.mustard).frame(width: 330, height: 330)
                    .position(x: geo.size.width + 55, y: 170).onbDrift(6, 8, period: 6)
                Circle().stroke(CX.cream.opacity(0.6), lineWidth: 2).frame(width: 190, height: 190)
                    .position(x: geo.size.width - 5, y: 170).onbDrift(-8, 5, period: 7)
                OnbPatientFace(name: "patient-3", size: 180, fill: .clear, speaking: active == 0)
                    .position(x: geo.size.width - 96, y: 205)
                    .onbPop(0.25, from: 0.6)

                VStack(alignment: .leading, spacing: 0) {
                    OnbEyebrow(text: "Why it works", color: CX.sand)
                    (onbEm("Theory in.\n", size: 34, color: CX.cream)
                     + Text("Clinical sense").font(CX.serif(34, .semibold).italic()).foregroundColor(CX.mustard)
                     + onbEm(" out.", size: 34, color: CX.cream))
                        .lineSpacing(-3)
                        .frame(maxWidth: 210, alignment: .leading)
                        .padding(.top, 12)
                }
                .padding(.horizontal, 28).padding(.top, geo.size.height < 700 ? 40 : 70)
                .onbRise(0, base: 0.1)

                VStack(spacing: 10) {
                    Spacer()
                    ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                        let on = i == active
                        HStack(spacing: 14) {
                            Text(s.0).font(CX.serif(20, .bold)).foregroundStyle(on ? CX.tomato : CX.mustard)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.1).font(.system(size: 15, weight: .bold))
                                Text(s.2).font(.system(size: 12.5)).opacity(0.8)
                            }
                            .foregroundStyle(on ? CX.inkFixed : CX.cream)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .background(CX.cream.opacity(on ? 1 : 0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .scaleEffect(on ? 1.02 : 1)
                        .onbRise(i, base: 0.35)
                    }
                    OnbCTA(title: "Continue", fill: CX.cream, text: CX.inkFixed, action: onNext)
                        .padding(.horizontal, -22)
                        .padding(.top, 14).padding(.bottom, 10)
                }
                .padding(.horizontal, 22)
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(1.4))
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.3))
                withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) { active = (active + 1) % steps.count }
            }
        }
    }
}

// MARK: - 10 · Specialties

private let onbSpecialties = ["Emergency", "Cardiology", "Respiratory", "Gastro", "Neurology", "Paediatrics",
                              "Obs & Gynae", "Psychiatry", "General surgery", "Endocrine", "Renal",
                              "Infectious disease", "Geriatrics", "Dermatology"]

struct OnbSpecialtiesScreen: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    var body: some View {
        OnbQuestion(progress: 0.74, q: "Which wards do you want to walk?",
                    sub: "Pick any — we'll weight your cases toward them.",
                    hints: ["case mix"], hintTrigger: a.specialties.joined() + "\(a.mixAll)",
                    ctaEnabled: !a.specialties.isEmpty || a.mixAll,
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(alignment: .leading, spacing: 22) {
                SimFlowLayout(spacing: 8) {
                    ForEach(Array(onbSpecialties.enumerated()), id: \.element) { i, s in
                        OnbChip(label: s, on: a.specialties.contains(s)) {
                            if let idx = a.specialties.firstIndex(of: s) { a.specialties.remove(at: idx) }
                            else { a.specialties.append(s) }
                        }
                        .onbPop(0.12 + Double(i) * 0.03, from: 0.7)
                    }
                }
                HStack(spacing: 12) {
                    OnbTile(color: CX.mustard, pattern: .rings)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mix in everything else too").font(.system(size: 15, weight: .bold)).foregroundStyle(CX.ink)
                        Text(a.hasExam ? "Recommended for \(a.examName ?? "") — any ward can appear" : "Recommended — any ward can appear")
                            .font(.system(size: 12.5)).foregroundStyle(CX.muted)
                    }
                    Spacer(minLength: 4)
                    Toggle("Mix in everything else too", isOn: $a.mixAll.withToggleFeedback()).labelsHidden()
                        .toggleStyle(CurionSwitchStyle(tint: CX.olive))
                }
                .padding(.horizontal, 14).padding(.vertical, 13)
                .background(CX.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(CX.ink, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                .onbRise(0, base: 0.55)
            }
        }
    }
}

// MARK: - 11 · Patients per day

struct OnbDailyScreen: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void
    private let options: [(n: Int, sub: String)] = [(1, "Steady · 15 min"), (2, "Serious · 30 min"),
                                                     (3, "Intense · 45 min"), (5, "Exam sprint · 75 min")]

    private var days: Int { a.weeksToExam.map { $0 * 7 } ?? 56 }
    private var projected: Int { a.pace * days }
    private var hasDate: Bool { a.hasExam && a.examDate != nil }
    /// The smallest pace (2+ a day) that covers ~200 cases before the exam.
    private var fits: Int? {
        guard hasDate else { return nil }
        return options.map(\.n).first { $0 >= 2 && $0 * days >= 200 } ?? 5
    }

    var body: some View {
        OnbQuestion(progress: 0.84, q: "How many patients a day?", sub: "A case takes about 15 minutes.",
                    hintLabel: "Sets", hints: ["daily plan", "finish date"], hintTrigger: "\(a.daily ?? 0)",
                    ctaEnabled: a.daily != nil,
                    onBack: onBack, onSkip: onNext, onNext: onNext) {
            VStack(spacing: 10) {
                ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                    OnbOption(title: "\(o.n) patient\(o.n == 1 ? "" : "s")", sub: o.sub,
                              badge: fits == o.n ? "Fits \(a.examName ?? "exam") date" : nil,
                              selected: a.daily == o.n, minHeight: 66) {
                        HStack(alignment: .bottom, spacing: 3) {
                            ForEach(0..<5, id: \.self) { b in
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(b < o.n ? CX.tomato : CX.hairline)
                                    .frame(width: 9, height: CGFloat(14 + b * 4))
                            }
                        }
                        .frame(width: 62, alignment: .leading)
                    } action: { a.daily = o.n }
                    .onbRise(i)
                }

                VStack(alignment: .leading, spacing: 4) {
                    OnbLabel(text: hasDate ? "By your exam" : "In 8 weeks")
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(projected)").font(CX.serif(34, .bold)).foregroundStyle(CX.ink)
                            .contentTransition(.numericText(value: Double(projected)))
                        Text(hasDate ? "patients seen before \(a.examName ?? "your exam")" : "patients seen · vs ~30 on a rotation")
                            .font(.system(size: 14)).foregroundStyle(CX.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(CX.creamCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.top, 8)
                .onbRise(5)
                .animation(.spring(response: 0.45, dampingFraction: 0.8), value: projected)
            }
        }
    }
}

// MARK: - 12 · Reminder — when does your shift start?

struct OnbReminderScreen: View {
    @ObservedObject var a: OnbAnswers
    let onBack: () -> Void
    let onNext: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            OnbQuestion(progress: 0.93, q: "When does your shift start?",
                        sub: "We'll nudge you when your patients are waiting.",
                        cta: "Turn on reminders", ctaEnabled: a.shift != nil,
                        onBack: onBack, onSkip: { skip() }, onNext: { turnOn() }) {
                VStack(spacing: 9) {
                    ForEach(Array(OnbShift.all.enumerated()), id: \.element.id) { i, s in
                        OnbOption(title: s.title, sub: s.sub, selected: a.shift == s) {
                            Text(s.time).font(.system(size: 14, weight: .heavy).monospacedDigit()).foregroundStyle(.white)
                                .frame(width: 58, height: 40)
                                .background(s.color, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        } action: { a.shift = s }
                        .onbRise(i)
                    }
                    if let s = a.shift {
                        preview(s)
                            .id(s.id)
                            .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                                    removal: .opacity))
                            .padding(.top, 9)
                    }
                }
                .animation(.spring(response: 0.5, dampingFraction: 0.72), value: a.shift)
            }
            Button("Not now") { skip() }
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(CX.muted)
                .padding(.bottom, 6)
        }
    }

    private func preview(_ s: OnbShift) -> some View {
        HStack(spacing: 10) {
            // The real app icon (graduate-doctor logo), as iOS shows it on a notification.
            Image("CurionAppIcon").resizable().scaledToFill()
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(CX.hairline, lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Curion").font(.system(size: 12, weight: .bold))
                    Spacer()
                    Text(s.time).font(.system(size: 12)).foregroundStyle(CX.muted)
                }
                Text("Mr Okafor, 58, is in A&E with breathlessness. He's asking for you.")
                    .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(CX.ink)
        }
        .padding(12)
        .background(CX.paper.opacity(0.95), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
        .shadow(color: CX.inkFixed.opacity(0.08), radius: 12, y: 8)
    }

    private func turnOn() {
        if let s = a.shift { NotificationManager.shared.scheduleDailyReminder(hour: s.hour, minute: s.minute) }
        onNext()
    }
    private func skip() {
        a.shift = nil
        NotificationManager.shared.cancelDailyReminder()
        onNext()
    }
}

// MARK: - 13 · Plan ready

struct OnbPlanScreen: View {
    @ObservedObject var a: OnbAnswers
    let onNext: () -> Void

    private var road: String { a.hasExam ? (a.examName ?? "your exam") : (a.goal?.road ?? "the wards") }
    private var rows: [(String, String, Color)] {
        let goal = a.goalSummary
        let level = a.level.map { l in
            let hints = l == "Confident" ? "no hints" : (l == "Junior" ? "hints on request" : "hints on")
            return "\(l) · \(hints)"
        } ?? "Clerk · hints on"
        let focus: String = {
            let picked = a.specialties.prefix(3).map(shortSpecialty)
            if picked.isEmpty { return "Every ward" }
            return picked.joined(separator: ", ") + (a.mixAll ? " + mix" : "")
        }()
        let reminder = a.shift.map { "\($0.time) \($0.title.lowercased())" } ?? "Off"
        return [("Goal", goal, CX.tomato), ("Level", level, CX.mustard),
                ("Daily", "\(a.pace) patient\(a.pace == 1 ? "" : "s") · \(a.pace * 15) min", CX.olive),
                ("Focus", focus, CX.blue), ("Reminder", reminder, CX.purple)]
    }

    private func shortSpecialty(_ s: String) -> String {
        ["Cardiology": "Cardio", "Respiratory": "Resp", "Neurology": "Neuro", "Paediatrics": "Paeds",
         "General surgery": "Surgery", "Infectious disease": "ID", "Obs & Gynae": "O&G"][s] ?? s
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                Circle().fill(CX.mustard).frame(width: 220, height: 220)
                    .offset(x: 70, y: -20).onbDrift(6, 6, period: 6)
                Circle().stroke(CX.blue.opacity(0.5), lineWidth: 2).frame(width: 140, height: 140)
                    .offset(x: 20, y: 30).onbDrift(-6, 5, period: 7)
                VixClip(anim: .idea, size: 150, fallback: .cheer)
                    .offset(x: 6, y: -4)
                    .onbPop(0.15, from: 0.6)

                VStack(alignment: .leading, spacing: 0) {
                    OnbEyebrow(text: "Plan ready").padding(.top, 26)
                    onbEm("Your road to\n*\(road)*", size: 32)
                        .lineSpacing(-3)
                        .frame(maxWidth: geo.size.width * 0.58, alignment: .leading)
                        .padding(.top, 10)

                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                            HStack(spacing: 12) {
                                Circle().fill(r.2).frame(width: 10, height: 10)
                                Text(r.0.uppercased()).font(.system(size: 12, weight: .bold)).kerning(0.5)
                                    .foregroundStyle(CX.muted).frame(width: 74, alignment: .leading)
                                Text(r.1).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(CX.ink)
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 14).padding(.vertical, 11)
                            .overlay(alignment: .top) { if i > 0 { Rectangle().fill(CX.hairline).frame(height: 1) } }
                            .onbRise(i, base: 0.35)
                        }
                    }
                    .background(CX.paper, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.ink, lineWidth: 2))
                    .padding(.top, geo.size.height < 700 ? 18 : 26)

                    OnbLabel(text: "Your first patient").padding(.top, 16).padding(.bottom, 10)
                        .onbRise(0, base: 0.75)
                    firstPatient.onbRise(1, base: 0.75)

                    Spacer(minLength: 12)
                    OnbCTA(title: "Meet your first patient", action: onNext)
                        .padding(.horizontal, -22).padding(.bottom, 10)
                }
                .padding(.horizontal, 22)
            }
        }
    }

    private var firstPatient: some View {
        HStack(spacing: 12) {
            OnbPatientFace(name: "patient-9", size: 62, stroke: .white)
            VStack(alignment: .leading, spacing: 2) {
                Text("Breathless in A&E").font(CX.serif(18, .bold))
                Text("Mr Okafor, 58 · Emergency · ~15 min").font(.system(size: 12.5)).opacity(0.9)
                HStack(spacing: 5) {
                    pill("FREE", icon: nil)
                    pill("VOICE", icon: "mic.fill")
                }
                .padding(.top, 4)
            }
            .foregroundStyle(.white)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous).fill(CX.tomato)
                .overlay(alignment: .topTrailing) {
                    Circle().stroke(.white.opacity(0.35), lineWidth: 2).frame(width: 120, height: 120).offset(x: 30, y: -30)
                }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func pill(_ t: String, icon: String?) -> some View {
        HStack(spacing: 3) {
            if let icon { Image(systemName: icon).font(.system(size: 8, weight: .bold)) }
            Text(t)
        }
        .font(.system(size: 10.5, weight: .bold))
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

// MARK: - 14 · Save — "Don't lose your plan."

struct OnbSaveScreen: View {
    @ObservedObject var a: OnbAnswers
    let onDone: () -> Void
    let onSignIn: () -> Void

    @State private var tilt = false
    @State private var lockBounce = 0

    private var title: String {
        if a.hasExam || a.goal == .rotations { return a.goalSummary }
        return "\(a.pace) patient\(a.pace == 1 ? "" : "s") a day"
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 700
            ZStack(alignment: .top) {
                Circle().fill(CX.mustard).frame(width: 220, height: 220)
                    .position(x: 50, y: 150).onbDrift(6, 8, period: 6)
                Circle().stroke(CX.blue.opacity(0.5), lineWidth: 2).frame(width: 170, height: 170)
                    .position(x: geo.size.width + 35, y: 260).onbDrift(-6, 6, period: 7)

                VStack(spacing: 0) {
                    // Brand mark, top-left (the wordmark — the graduate-doctor logo is app-icon only).
                    OnbWordmark(size: 26)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24).padding(.top, 6)
                        .onbRise(0, base: 0.05)

                    planCard
                        .padding(.horizontal, 34).padding(.top, compact ? 6 : 12)
                        .scaleEffect(compact ? 0.88 : 1)

                    VStack(spacing: 10) {
                        onbEm("Don't lose your *plan*.", size: 30)
                        Text("Create a free account to keep it.").font(.system(size: 14.5)).foregroundStyle(CX.muted)
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(Array(["Synced on\nevery device", "Scores &\ndebriefs saved", "First case\nfree"].enumerated()), id: \.offset) { i, t in
                                VStack(spacing: 5) {
                                    Image(systemName: "checkmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                                        .frame(width: 22, height: 22).background(CX.olive, in: Circle())
                                        .onbPop(0.6 + Double(i) * 0.12, from: 0.2)
                                    Text(t).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(CX.ink)
                                        .multilineTextAlignment(.center)
                                }
                                .frame(width: 92)
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(.horizontal, 30).padding(.top, compact ? 6 : 26)
                    .onbRise(0, base: 0.3)

                    Spacer(minLength: 10)

                    OnbAuthButtons(onDone: onDone) {
                        Button(action: onSignIn) {
                            (Text("Already have an account? ").foregroundColor(CX.muted) + Text("Sign in").bold().foregroundColor(CX.ink))
                                .font(.system(size: 12.5))
                        }
                        .padding(.top, 6)
                    }
                    .padding(.horizontal, 22).padding(.bottom, 10)
                    .onbRise(1, base: 0.45)
                }
            }
        }
    }

    private var planCard: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(CX.blue)
                .frame(height: 200).padding(.horizontal, 10)
                .rotationEffect(.degrees(tilt ? -5 : 0))
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("YOUR PLAN").font(.system(size: 10.5, weight: .heavy)).kerning(1.2).foregroundStyle(CX.tomato)
                        Text(title).font(CX.serif(21, .bold)).foregroundStyle(CX.ink)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    Spacer()
                    Image(systemName: "lock.fill").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).background(CX.olive, in: Circle())
                        .symbolEffect(.bounce, value: lockBounce)
                }
                HStack(spacing: 6) {
                    ForEach(Array(["M", "T", "W", "T", "F", "S", "S"].enumerated()), id: \.offset) { i, d in
                        VStack(spacing: 4) {
                            Text(d).font(.system(size: 10, weight: .bold)).foregroundStyle(CX.muted)
                            Text(i == 0 ? "TODAY" : "\(a.pace)")
                                .font(.system(size: i == 0 ? 8.5 : 10, weight: .heavy))
                                .foregroundStyle(i == 0 ? .white : CX.muted)
                                .frame(maxWidth: .infinity).frame(height: 30)
                                .background(i == 0 ? CX.tomato : CX.creamCard, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                }
                HStack(spacing: 10) {
                    OnbPatientFace(name: "patient-9", size: 44, fill: OnbPalette.white, stroke: CX.ink)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Mr Okafor is waiting").font(.system(size: 13.5, weight: .bold)).foregroundStyle(CX.inkFixed)
                        Text("Breathless in A&E · first case free").font(.system(size: 11.5)).foregroundStyle(CX.inkFixed.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Text("LIVE").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(CX.tomato, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Color(hex: 0xF7E6C4), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(14)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(CX.ink).offset(y: 4)
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(CX.paper)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.ink, lineWidth: 2))
            .padding(.top, 14)
        }
        .onbPop(0.05, from: 0.85)
        .onAppear {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.6).delay(0.25)) { tilt = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { lockBounce += 1 }
        }
    }
}

// MARK: - Shared sign-in buttons (Apple · Google · email)

/// The three sign-in options used by "Don't lose your plan" and the returning-
/// user sign-in page. Binds the account (cloud profile) before calling onDone.
struct OnbAuthButtons<Footer: View>: View {
    let onDone: () -> Void
    @ViewBuilder var footer: Footer

    @EnvironmentObject var app: AppState
    @EnvironmentObject var sb: SupabaseService
    @State private var working: String?
    @State private var error: String?
    @State private var showEmail = false

    var body: some View {
        VStack(spacing: 10) {
            button("Continue with Apple", icon: "applelogo", fg: .white, bg: .black, border: nil, provider: "apple")
            button("Continue with Google", icon: "g.circle.fill", fg: CX.ink, bg: CX.paper, border: CX.hairline, provider: "google")
            Button { showEmail = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "envelope.fill")
                    Text("Continue with email")
                }
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(CX.ink)
                .frame(maxWidth: .infinity).frame(height: 52)
                .overlay(Capsule().stroke(CX.ink, lineWidth: 1.5))
            }
            .buttonStyle(PressStyle())
            .disabled(working != nil)
            if let error {
                Text(error).font(.system(size: 12.5)).foregroundStyle(CX.tomato).multilineTextAlignment(.center)
            }
            footer
        }
        .sheet(isPresented: $showEmail) { EmailSignInSheet(onSignedIn: onDone) }
    }

    private func button(_ title: String, icon: String, fg: Color, bg: Color, border: Color?, provider: String) -> some View {
        Button { signIn(provider) } label: {
            HStack(spacing: 8) {
                if working == provider { ProgressView().tint(fg) } else { Image(systemName: icon) }
                Text(title)
            }
            .font(.system(size: 16, weight: .semibold)).foregroundStyle(fg)
            .frame(maxWidth: .infinity).frame(height: 52)
            .background(bg, in: Capsule())
            .overlay { if let border { Capsule().stroke(border, lineWidth: 1.5) } }
        }
        .buttonStyle(PressStyle())
        .disabled(working != nil)
    }

    private func signIn(_ provider: String) {
        error = nil; working = provider
        Task {
            do {
                _ = try await sb.signInWithOAuth(provider: provider)
                await app.bindAccount()
                working = nil
                onDone()
            } catch {
                working = nil
                self.error = (error as? LocalizedError)?.errorDescription ?? "Sign-in failed. Please try again."
            }
        }
    }
}

// MARK: - Wordmark

/// Lowercase "curion" with the mustard dot on the i (matches the website).
struct OnbWordmark: View {
    var size: CGFloat = 24
    var color: Color = CX.ink
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("cur")
            Text("\u{0131}")
                .overlay(alignment: .top) {
                    Circle().fill(CX.mustard)
                        .frame(width: size * 0.2, height: size * 0.2)
                        .offset(y: size * 0.1)
                }
            Text("on")
        }
        .font(CX.serif(size, .bold))
        .kerning(-size * 0.02)
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Curion")
    }
}

// MARK: - Returning user — sign in

/// "Welcome back" page opened from the hook's Sign in link: a ward-round card
/// with the patients waiting and the case they left mid-way, Dr. Vix waving,
/// then the sign-in options.
struct OnbSignInScreen: View {
    let onDone: () -> Void
    /// Show "New to Curion? Start here" (onboarding only — not from the Me tab).
    var showStartHere = true
    /// Headline (*word* = tomato italic) and line under it — reworded where the
    /// page is used mid-app (e.g. "Sign in to see your score" after a case).
    var title = "Welcome *back*, doctor."
    var subtitle = "Sign in to pick up your plan, scores and notes right where you left off."
    /// Close (X). Defaults to dismissing the presented page.
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var tilt = false
    @State private var steps = 0

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 700
            ZStack(alignment: .top) {
                Circle().fill(CX.mustard).frame(width: 230, height: 230)
                    .position(x: geo.size.width + 40, y: 120).onbDrift(6, 8, period: 6)
                Circle().stroke(CX.tomato.opacity(0.35), lineWidth: 2).frame(width: 160, height: 160)
                    .position(x: -10, y: 330).onbDrift(-6, 6, period: 7)

                VStack(spacing: 0) {
                    HStack {
                        OnbWordmark(size: 22)
                        Spacer()
                        Button { if let onClose { onClose() } else { dismiss() } } label: {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(CX.ink)
                                .frame(width: 34, height: 34)
                                .background(CX.paper, in: Circle())
                                .overlay(Circle().stroke(CX.hairline, lineWidth: 1.5))
                        }
                        .buttonStyle(PressStyle())
                    }
                    .padding(.horizontal, 24).padding(.top, 20)

                    Spacer(minLength: compact ? 8 : 12)

                    wardCard
                        .padding(.horizontal, 30)
                        .scaleEffect(compact ? 0.9 : 1)

                    VStack(spacing: 10) {
                        onbEm(title, size: 30)
                            .multilineTextAlignment(.center)
                        Text(subtitle)
                            .font(.system(size: 14.5)).foregroundStyle(CX.muted).lineSpacing(2)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(Array([("map.fill", "Your plan &\nreminders", CX.blue),
                                           ("chart.bar.fill", "Scores &\ndebriefs", CX.tomato),
                                           ("book.closed.fill", "Insights &\nnotes", CX.mustard)].enumerated()), id: \.offset) { i, r in
                                VStack(spacing: 6) {
                                    Image(systemName: r.0).font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                        .frame(width: 30, height: 30).background(r.2, in: Circle())
                                        .onbPop(0.7 + Double(i) * 0.12, from: 0.2)
                                    Text(r.1).font(.system(size: 12, weight: .semibold)).foregroundStyle(CX.ink)
                                        .multilineTextAlignment(.center)
                                }
                                .frame(width: 92)
                            }
                        }
                        .padding(.top, compact ? 4 : 10)
                    }
                    .padding(.horizontal, 30).padding(.top, compact ? 10 : 34)
                    .onbRise(0, base: 0.3)

                    Spacer(minLength: 12)

                    OnbAuthButtons(onDone: onDone) {
                        VStack(spacing: 8) {
                            if showStartHere {
                                Button { dismiss() } label: {
                                    (Text("New to Curion? ").foregroundColor(CX.muted) + Text("Start here").bold().foregroundColor(CX.ink))
                                        .font(.system(size: 13))
                                }
                            }
                            Text("By continuing, you agree to our terms & privacy policy.")
                                .font(.system(size: 11)).foregroundStyle(CX.muted)
                        }
                        .padding(.top, 6)
                    }
                    .padding(.horizontal, 22).padding(.bottom, 12)
                    .onbRise(1, base: 0.4)
                }
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(0.9))
            for i in 1...2 {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) { steps = i }
                try? await Task.sleep(for: .seconds(0.4))
            }
        }
    }

    /// A tilted ward-round card: who's waiting, and the case left mid-way.
    private var wardCard: some View {
        VStack(alignment: .leading, spacing: 12) {
                HStack {
                    OnbEyebrow(text: "Ward round · today")
                    Spacer()
                    Text("LIVE").font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(CX.tomato, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                Text("Your patients are waiting").font(CX.serif(21, .bold)).foregroundStyle(CX.ink)
                HStack(spacing: -12) {
                    ForEach(Array(["patient-5", "patient-9", "patient-3"].enumerated()), id: \.offset) { i, n in
                        OnbPatientFace(name: n, size: 46, fill: [CX.sand, OnbPalette.white, Color(hex: 0xF1CF8E)][i], stroke: CX.ink)
                            .onbPop(0.25 + Double(i) * 0.12, from: 0.4)
                    }
                    Text("Your plan, scores\n& debriefs are saved")
                        .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(CX.muted)
                        .padding(.leading, 24)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("RESUME · CHEST PAIN, MRS RAO").font(.system(size: 10, weight: .bold)).kerning(0.8).foregroundStyle(CX.muted)
                    HStack(spacing: 5) {
                        ForEach(Array(["History", "Exam", "Ix", "Dx", "Plan"].enumerated()), id: \.offset) { i, t in
                            let done = i < steps
                            Text(done ? "✓ \(t)" : t).font(.system(size: 10.5, weight: .bold))
                                .lineLimit(1).minimumScaleFactor(0.7)
                                .foregroundStyle(done ? .white : CX.muted)
                                .frame(maxWidth: .infinity).padding(.vertical, 6)
                                .background(done ? CX.olive : CX.creamCard, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                }
                .padding(.trailing, 64)
            }
            .padding(16)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(CX.ink).offset(y: 4)
                    RoundedRectangle(cornerRadius: 22, style: .continuous).fill(CX.paper)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.ink, lineWidth: 2))
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(CX.blue)
                    .padding(.horizontal, 10).padding(.top, -10).padding(.bottom, -14)
                    .rotationEffect(.degrees(tilt ? 4 : 0))
            }
            .overlay(alignment: .bottomTrailing) {
                VixClip(anim: .wave, size: 112, fallback: .idle)
                    .offset(x: 22, y: 26)
                    .onbPop(0.5, from: 0.5, haptic: true)
            }
            .onbPop(0.05, from: 0.85)
        .onAppear { withAnimation(.spring(response: 0.7, dampingFraction: 0.6).delay(0.2)) { tilt = true } }
    }
}

// MARK: - AMC exam mode activated (after the exam step)

/// Shown only for goal "Pass a licensing exam" + exam "AMC Clinical" (never for
/// university exams). Confirms the whole app switches to AMC stations.
struct OnbAMCModeScreen: View {
    let onBack: () -> Void
    let onNext: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OnbNav(progress: 0.60, onBack: onBack)
            onbEm("AMC exam mode is *activated*.", size: 30)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24).padding(.top, 26)
                .onbRise(0, base: 0.05)
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(CX.olive)
                Text("AMC Clinical selected").font(.system(size: 15, weight: .bold)).foregroundStyle(CX.ink)
            }
            .padding(.horizontal, 24).padding(.top, 10)
            .onbRise(1, base: 0.05)

            VStack(alignment: .leading, spacing: 12) {
                point("timer", "AMC-style stations: 2 minutes' reading, then 8 minutes of timed tasks with a bell.")
                point("person.2.fill", "A strict standardised patient, and an examiner who gives only the findings you ask for.")
                point("checklist", "Marked like the AMC: domains, key steps and a global rating — pass is 4 out of 7.")
                point("chart.bar.fill", "Separate AMC progress. Switch exam mode off any time in Me.")
                point("crown.fill", "Exam mode is part of Curion Pro.")
            }
            .padding(.horizontal, 24).padding(.top, 22)
            .onbRise(2, base: 0.1)

            Spacer(minLength: 8)
            DoctorFigure("Doctor_Idea", height: 190)
                .frame(maxWidth: .infinity)
                .onbPop(0.3, from: 0.8)
            OnbCTA(title: "Continue", action: onNext).padding(.bottom, 10).onbRise(4, base: 0.4)
        }
    }

    private func point(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 15, weight: .bold)).foregroundStyle(CX.tomato).frame(width: 22)
            Text(text).font(.system(size: 15.5, weight: .medium)).foregroundStyle(CX.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
