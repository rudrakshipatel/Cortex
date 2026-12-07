import SwiftUI

// =============================================================================
// Cortex — Simulator Case walkthrough.
//
// A SEPARATE, in-encounter spotlight tour that teaches a first-time player the
// controls of a live Simulator Case. It is independent of the main app tour
// (CoachTour.swift) — its own 9-step sequence, its own per-user persistence key,
// its own version — and it reuses the improved settle-then-reveal spotlight
// rendering (dim backdrop, rounded cut-out, branded tooltip) from the main tour.
//
// It spans TWO hosts that share one coordinator:
//   • the encounter screen (SimEncounterView)  — steps 1–6 and 9 + completion
//   • the Perform sheet      (SimActSheet)      — steps 7–8
// The coordinator opens Perform before step 7 and closes it before step 9; each
// host renders its own overlay and draws the spotlight only for its own steps,
// while the encounter stays dimmed throughout so there is never an undimmed flash.
//
// It is PURELY educational: the dim backdrop swallows every tap, the sheet is
// opened/closed programmatically (never by a real control tap), and no step ever
// submits a question, toggles the mic, runs a clinical action, or touches state.
// =============================================================================

// MARK: - Targets

/// The spotlightable controls of a live encounter. Each maps to one real view via
/// `.simTourTarget(_:)`; the overlay resolves its on-screen rect (no hardcoded
/// coordinates). `location` says which host owns it.
enum SimTourTarget: Hashable {
    case vitals, avatar, composer, mic, chart, perform, confidence   // encounter screen
    case clinicalMoves, askDrVix                                      // Perform sheet
}

enum SimTourHost { case encounter, perform }

struct SimTourStep {
    let target: SimTourTarget
    let host: SimTourHost
    let title: String
    let body: String
}

/// Collects the on-screen bounds of every `.simTourTarget(_:)` in the subtree.
struct SimTourAnchorKey: PreferenceKey {
    static let defaultValue: [SimTourTarget: Anchor<CGRect>] = [:]
    static func reduce(value: inout [SimTourTarget: Anchor<CGRect>],
                       nextValue: () -> [SimTourTarget: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    /// Register this view as a walkthrough target (tracks the real view, so the
    /// spotlight stays correct across device sizes / safe areas).
    func simTourTarget(_ id: SimTourTarget) -> some View {
        anchorPreference(key: SimTourAnchorKey.self, value: .bounds) { [id: $0] }
    }
    /// Tag a scrollable row with a target's id so a `ScrollViewReader` can scroll
    /// it into view. Applies `.id` only when non-nil.
    @ViewBuilder func simTourScrollID(_ id: SimTourTarget?) -> some View {
        if let id { self.id(id) } else { self }
    }
}

// MARK: - Coordinator

@MainActor
final class SimWalkthrough: ObservableObject {
    /// Bump when the walkthrough is meaningfully redesigned so it shows again once.
    static let version = 1
    private static let doneKey = "cx.simWalkthrough.doneUserIds.v\(version)"

    @Published private(set) var isActive = false
    @Published private(set) var index = 0
    /// Whether the player's mic is currently locked (free player on the free case).
    /// Set by the host before the tour starts so step 4's copy is accurate.
    var micLocked = false

    private let stepsRaw: [SimTourStep] = [
        .init(target: .vitals, host: .encounter,
              title: "Patient vitals",
              body: "Here you can monitor your patient's vital signs, including heart rate, blood pressure, oxygen saturation, respiratory rate and temperature. Tap the panel any time to open the live monitor."),
        .init(target: .avatar, host: .encounter,
              title: "Your patient",
              body: "Meet your virtual patient. Listen carefully to their symptoms and use your clinical skills to understand their condition."),
        .init(target: .composer, host: .encounter,
              title: "Ask the patient",
              body: "Ask your patient questions about their symptoms, medical history and other relevant details. Gather information just as you would during a real clinical encounter."),
        .init(target: .mic, host: .encounter,
              title: "Voice interaction",
              body: ""),   // filled in by `body(for:)` — depends on whether voice is unlocked
        .init(target: .chart, host: .encounter,
              title: "Clinical chart",
              body: "Access the patient's clinical chart to review relevant clinical information and recorded findings."),
        .init(target: .perform, host: .encounter,
              title: "Perform",
              body: "Ready to take clinical action? Open Perform to examine, investigate, treat and manage your patient."),
        .init(target: .clinicalMoves, host: .perform,
              title: "Clinical moves",
              body: "Choose from clinical actions such as examination, ordering investigations, initial treatment, referral, discharge and transfer."),
        .init(target: .askDrVix, host: .perform,
              title: "Ask Dr. Vix",
              body: "Need guidance? Ask Dr. Vix for help understanding what to do next and identifying anything you might have missed."),
    ]

    var steps: [SimTourStep] { stepsRaw }
    var current: SimTourStep? { stepsRaw.indices.contains(index) ? stepsRaw[index] : nil }
    /// True once past the final step — the completion card is showing (on the
    /// encounter host).
    var showingCompletion: Bool { isActive && index >= stepsRaw.count }

    /// Accurate copy for the current step (step 4 depends on the voice lock).
    func body(for step: SimTourStep) -> String {
        if step.target == .mic {
            return micLocked
                ? "Prefer speaking? Voice interaction lets you talk naturally with your patient. It's a Pro feature — unlock Pro to use your voice during cases."
                : "Prefer speaking? Use voice interaction to communicate naturally with your virtual patient."
        }
        return step.body
    }

    // --- persistence (versioned, per authenticated user — SEPARATE from the main tour) ---
    private func doneUserIds() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Self.doneKey) ?? [])
    }
    private func markDone(_ userId: String) {
        var ids = doneUserIds(); ids.insert(userId)
        UserDefaults.standard.set(Array(ids), forKey: Self.doneKey)
    }
    private var userId: String? { SupabaseService.shared.userId }

    /// Start on the player's FIRST eligible Simulator Case — once per user, per
    /// version. No-op before sign-in, if already seen, or if already running.
    @discardableResult
    func startIfNeeded() -> Bool {
        guard !isActive,
              SupabaseService.shared.isSignedIn,
              let uid = userId,
              !doneUserIds().contains(uid) else { return false }
        index = 0
        isActive = true
        return true
    }

    func next() { guard isActive else { return }; if index < stepsRaw.count { index += 1 } }
    func back() { if isActive, index > 0 { index -= 1 } }
    /// Skip counts as completion so it never auto-restarts.
    func skip() { finish() }

    func finish() {
        if let uid = userId { markDone(uid) }
        isActive = false
        index = 0
    }
}

// MARK: - Host modifier

extension View {
    /// Hosts the walkthrough overlay above this content, resolving target anchors
    /// from the subtree's `.simTourTarget(_:)` modifiers. Place on the root of the
    /// encounter screen AND on the root of the Perform sheet, passing the matching
    /// `host`; both share the same coordinator.
    func simWalkthroughHost(_ tour: SimWalkthrough, host: SimTourHost) -> some View {
        overlayPreferenceValue(SimTourAnchorKey.self) { anchors in
            // The reader ignores the safe area so its origin is the physical
            // top-left — the same space the overlay paints in.
            GeometryReader { geo in
                SimSpotlightOverlay(tour: tour, host: host, anchors: anchors,
                                    screen: geo.size, resolve: { geo[$0] })
            }
            .ignoresSafeArea()
        }
    }

    /// Apply the walkthrough host only when a coordinator is present (so the sheet
    /// still builds without one, e.g. in previews).
    @ViewBuilder func simWalkthroughHostIfPresent(_ tour: SimWalkthrough?, host: SimTourHost) -> some View {
        if let tour { self.simWalkthroughHost(tour, host: host) } else { self }
    }
}

// MARK: - Auto-scroll bridge (Perform sheet)

/// Place inside a `ScrollViewReader` to scroll the current walkthrough target
/// into view before the spotlight reveals. `owns` are the targets this scroll
/// view tagged with `.simTourScrollID(_:)`.
struct SimTourScrollProxy: View {
    @ObservedObject var tour: SimWalkthrough
    let proxy: ScrollViewProxy
    let owns: Set<SimTourTarget>

    var body: some View {
        Color.clear.frame(width: 0, height: 0).allowsHitTesting(false)
            .onChange(of: tour.index) { _, _ in scrollNow() }
            .onAppear { scrollNow() }
    }
    private func scrollNow() {
        guard tour.isActive, let t = tour.current?.target, owns.contains(t) else { return }
        withAnimation(.easeInOut(duration: 0.38)) { proxy.scrollTo(t, anchor: .center) }
    }
}

// MARK: - Overlay

private struct SimSpotlightOverlay: View {
    @ObservedObject var tour: SimWalkthrough
    let host: SimTourHost
    let anchors: [SimTourTarget: Anchor<CGRect>]
    let screen: CGSize
    let resolve: (Anchor<CGRect>) -> CGRect

    @State private var cardHeight: CGFloat = 220
    @State private var displayRect: CGRect? = nil
    @State private var latestRect: CGRect? = nil
    @State private var ringOpacity: Double = 0
    @State private var tooltipOpacity: Double = 0
    @State private var settling = false
    @State private var earliestReveal = Date()
    @State private var revealTask: Task<Void, Never>? = nil

    private let margin: CGFloat = 20
    private let gap: CGFloat = 16
    private let pad: CGFloat = 8

    /// Is the CURRENT step one this host owns and spotlights?
    private var ownsCurrentStep: Bool {
        guard let step = tour.current else { return false }
        return step.host == host
    }
    /// The current step's on-screen rect, when this host owns it.
    private var targetRect: CGRect? {
        guard let step = tour.current, step.host == host else { return nil }
        return anchors[step.target].map(resolve)
    }
    /// The encounter host dims throughout the tour (so the screen behind the
    /// Perform sheet never flashes undimmed); the Perform host dims only while a
    /// Perform step is current.
    private var backdropVisible: Bool {
        guard tour.isActive else { return false }
        if tour.showingCompletion { return host == .encounter }
        return host == .encounter ? true : ownsCurrentStep
    }

    var body: some View {
        Group {
            if backdropVisible || (tour.isActive && tour.showingCompletion && host == .encounter) {
                overlay
            } else {
                Color.clear.allowsHitTesting(false)
            }
        }
        .onAppear { sync() }
        .onChange(of: tour.isActive) { _, active in active ? enterTransition() : reset() }
        .onChange(of: tour.index) { _, _ in enterTransition() }
        .onChange(of: targetRect) { _, new in
            latestRect = new
            onTargetMoved(new)
        }
    }

    private var overlay: some View {
        ZStack(alignment: .topLeading) {
            if tour.showingCompletion, host == .encounter {
                Color.black.opacity(0.64).ignoresSafeArea()
                SimWalkthroughCompletionCard { withAnimation(.easeInOut(duration: 0.25)) { tour.finish() } }
                    .frame(maxWidth: 360)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 24)
            } else {
                // Dimmed backdrop + tap-swallowing catcher so no underlying control
                // can fire during the walkthrough.
                Color.black.opacity(0.64)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { /* swallow */ }
                    .reverseMask {
                        if let r = displayRect {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .frame(width: r.width, height: r.height)
                                .position(x: r.midX, y: r.midY)
                        }
                    }

                if let r = displayRect {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(CX.mustard, lineWidth: 3)
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                        .opacity(ringOpacity)
                        .allowsHitTesting(false)
                }

                if ownsCurrentStep {
                    tooltip
                        .frame(width: screen.width - margin * 2)
                        .background(HeightReader(height: $cardHeight))
                        .offset(x: margin, y: tooltipY)
                        .opacity(tooltipOpacity)
                }
            }
        }
    }

    // MARK: Geometry

    private var cornerRadius: CGFloat {
        let base = (latestRect ?? displayRect).map { $0.insetBy(dx: -pad, dy: -pad) }
        guard let r = base, r.width > 1 else { return 18 }
        if abs(r.width - r.height) < 14, min(r.width, r.height) < 84 { return min(r.width, r.height) / 2 }
        return 18
    }

    private var tooltipY: CGFloat {
        let safeTop: CGFloat = 70, safeBottom: CGFloat = 44
        guard let r = latestRect?.insetBy(dx: -pad, dy: -pad) else {
            return max(safeTop, (screen.height - cardHeight) / 2)
        }
        let below = r.midY < screen.height / 2
        let raw = below ? (r.maxY + gap) : (r.minY - gap - cardHeight)
        return min(max(raw, safeTop), screen.height - cardHeight - safeBottom)
    }

    // MARK: Settle → reveal

    private func sync() {
        if tour.isActive { enterTransition() } else { reset() }
    }

    private func enterTransition() {
        guard tour.isActive else { reset(); return }
        // Nothing to spotlight on this host for this step (e.g. a Perform step on
        // the encounter host, or the completion card) — just collapse the cut-out
        // and keep the backdrop (if any).
        guard ownsCurrentStep, !tour.showingCompletion else {
            revealTask?.cancel()
            settling = false
            withAnimation(.easeInOut(duration: 0.16)) {
                ringOpacity = 0; tooltipOpacity = 0
                if let r = displayRect { displayRect = CGRect(x: r.midX, y: r.midY, width: 0, height: 0) }
            }
            return
        }
        settling = true
        earliestReveal = Date().addingTimeInterval(0.42)   // cover sheet present / dismiss + scroll
        withAnimation(.easeInOut(duration: 0.16)) {
            ringOpacity = 0; tooltipOpacity = 0
            if let r = displayRect { displayRect = CGRect(x: r.midX, y: r.midY, width: 0, height: 0) }
        }
        latestRect = targetRect
        scheduleReveal(after: 0.42)
    }

    private func onTargetMoved(_ new: CGRect?) {
        if settling {
            scheduleReveal(after: 0.16)
        } else if ringOpacity > 0, ownsCurrentStep, let r = new {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                displayRect = r.insetBy(dx: -pad, dy: -pad)
            }
        }
    }

    private func scheduleReveal(after delay: Double) {
        revealTask?.cancel()
        revealTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard !Task.isCancelled, settling else { return }
            let remaining = earliestReveal.timeIntervalSinceNow
            if remaining > 0.01 { scheduleReveal(after: remaining); return }
            reveal()
        }
    }

    private func reveal() {
        settling = false
        guard tour.isActive, ownsCurrentStep, !tour.showingCompletion else { return }
        guard let base = latestRect else {
            withAnimation(.easeInOut(duration: 0.25)) { tooltipOpacity = 1 }
            return
        }
        let full = base.insetBy(dx: -pad, dy: -pad)
        displayRect = CGRect(x: full.midX, y: full.midY, width: 0, height: 0)
        withAnimation(.spring(response: 0.46, dampingFraction: 0.82)) {
            displayRect = full
            ringOpacity = 1
        }
        withAnimation(.easeInOut(duration: 0.3).delay(0.05)) { tooltipOpacity = 1 }
    }

    private func reset() {
        revealTask?.cancel(); revealTask = nil
        settling = false
        displayRect = nil; latestRect = nil; ringOpacity = 0; tooltipOpacity = 0
    }

    // MARK: Tooltip

    private var tooltip: some View {
        let step = tour.current
        let isLast = tour.index == tour.steps.count - 1
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(tour.index + 1) / \(tour.steps.count)")
                    .font(.system(size: 11, weight: .bold)).kerning(1.2).foregroundStyle(CX.orange)
                Spacer()
                Button { withAnimation(.easeInOut(duration: 0.22)) { tour.skip() } } label: {
                    Text("Skip").font(CX.label(13)).foregroundStyle(CX.navySoft)
                }
            }
            Text(step?.title ?? "")
                .font(CX.title(22)).foregroundStyle(CX.navy)
            Text(step.map { tour.body(for: $0) } ?? "")
                .font(CX.body(15)).foregroundStyle(CX.navySoft)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if tour.index > 0 {
                    Button { withAnimation(.easeInOut(duration: 0.22)) { tour.back() } } label: {
                        Text("Back").font(CX.heading(16)).foregroundStyle(CX.navy)
                            .frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(CX.paper, in: Capsule())
                            .overlay(Capsule().stroke(CX.ink, lineWidth: 1.5))
                    }
                }
                Button { withAnimation(.easeInOut(duration: 0.26)) { tour.next() } } label: {
                    Text(isLast ? "Finish" : "Next")
                        .font(CX.heading(16)).foregroundStyle(CX.onCta)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(CX.cta, in: Capsule())
                }
            }
        }
        .padding(18)
        .background(CX.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
        .shadow(color: CX.inkFixed.opacity(0.18), radius: 18, y: 8)
    }
}

/// Reports the measured height of its parent back up via a binding.
private struct HeightReader: View {
    @Binding var height: CGFloat
    var body: some View {
        GeometryReader { geo in
            Color.clear.onAppear { height = geo.size.height }
                .onChange(of: geo.size.height) { _, h in height = h }
        }
    }
}

// MARK: - Completion card

/// "Your toolkit": Dr. Vix holding an X-ray (Doctor_XRay.riv) steps out over
/// the top of a pale-blue panel, beside the title. Below, a replica of the
/// encounter tool bar where a gold ring hops Ask → Chart → Perform → Dr. Vix on
/// a loop; the active tool fills with its colour and a tip card above explains it.
private struct SimWalkthroughCompletionCard: View {
    var onDone: () -> Void
    @State private var shown = false
    @State private var active = 0
    @Namespace private var ringNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Tool { let name, tip, icon: String; let color, kicker: Color }
    private let tools: [Tool] = [
        Tool(name: "Ask", tip: "Speak or type your questions", icon: "mic.fill", color: CX.tomato, kicker: CX.tomato),
        Tool(name: "Chart", tip: "Review findings and results", icon: "doc.text", color: CX.blue, kicker: Color.dyn(0x33719F, 0x8DB8DA)),
        Tool(name: "Perform", tip: "Examine, investigate, treat", icon: "stethoscope", color: CX.olive, kicker: Color.dyn(0x667A2E, 0xA9BD6B)),
        Tool(name: "Dr. Vix", tip: "A nudge when you're stuck", icon: "lightbulb", color: CX.mustard, kicker: Color.dyn(0x9A6A14, 0xE3A23E)),
    ]
    private static let panel = Color.dyn(0xDCE8F2, 0x22324A)
    private static let tipFill = Color.dyn(0xFFFFFF, 0x24172D)

    var body: some View {
        VStack(spacing: 0) {
            header
            tipCard.padding(.top, 14)
            dock.padding(.top, 24)
            Text("Tap any tool, any time during the case.")
                .font(CX.body(13)).foregroundStyle(CX.navySoft)
                .padding(.top, 8)
            Button(action: onDone) {
                Text("Start Consultation").font(CX.heading(18)).foregroundStyle(CX.onCta)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(CX.cta, in: Capsule())
            }
            .padding(.top, 14)
        }
        .padding(16)
        .padding(.bottom, 2)
        .background(CX.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(CX.tileEdge, lineWidth: 1))
        .shadow(color: CX.inkFixed.opacity(0.2), radius: 24, y: 10)
        .scaleEffect(shown ? 1 : 0.8).opacity(shown ? 1 : 0)
        .animation(.spring(response: 0.45, dampingFraction: 0.72), value: shown)
        // Dr. Vix rises above the card's top edge, so leave room for him.
        .padding(.top, 52)
        .onAppear {
            if reduceMotion { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { shown = true } }
            else { shown = true }
        }
        .task {
            guard !reduceMotion else { return }
            try? await Task.sleep(for: .seconds(2))
            while !Task.isCancelled {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) { active = (active + 1) % tools.count }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// Pale-blue panel; the title sits above Dr. Vix in z-order, and Dr. Vix is
    /// NOT clipped: his head and X-ray rise over the top, his shoes stay inside.
    private var header: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(Self.panel)
            .frame(height: 206)
            .overlay(alignment: .bottomTrailing) {
                DoctorFigure("Doctor_XRay", height: 258)
                    .offset(x: 30, y: -2)
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("YOUR TOOLKIT").font(.system(size: 10, weight: .heavy)).tracking(1.4)
                        .foregroundStyle(Color.dyn(0x33719F, 0x8DB8DA))
                    Text("You're ready\nto take\nthe lead!")
                        .font(CX.title(24)).foregroundStyle(CX.navy)
                        .lineSpacing(-2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 16).padding(.top, 22)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
    }

    private var tipCard: some View {
        let t = tools[active]
        return VStack(alignment: .leading, spacing: 3) {
            Text(t.name.uppercased()).font(.system(size: 10, weight: .heavy)).tracking(1.4).foregroundStyle(t.kicker)
            Text(t.tip).font(.system(size: 14, weight: .semibold)).foregroundStyle(CX.ink)
        }
        .id(active)
        .transition(.opacity)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
        .padding(.horizontal, 14)
        .background(Self.tipFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: CX.inkFixed.opacity(0.08), radius: 7, y: 4)
    }

    private var dock: some View {
        HStack(spacing: 0) {
            ForEach(Array(tools.enumerated()), id: \.offset) { i, t in
                VStack(spacing: 5) {
                    ZStack {
                        Circle().fill(i == active ? t.color : Color.white.opacity(0.1))
                        Image(systemName: t.icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(CX.cream)
                    }
                    .frame(width: 40, height: 40)
                    .background {
                        if i == active {
                            Circle().stroke(CX.mustard, lineWidth: 3)
                                .frame(width: 48, height: 48)
                                .overlay(alignment: .top) {
                                    Capsule().fill(CX.mustard).frame(width: 3, height: 29).offset(y: -29)
                                }
                                .matchedGeometryEffect(id: "ring", in: ringNS)
                        }
                    }
                    Text(t.name).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(CX.cream.opacity(0.85))
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 9).padding(.bottom, 8)
            }
        }
        .background(CX.inkFill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(CX.tileEdge, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your tools: Ask, Chart, Perform and Dr. Vix")
    }
}

#if DEBUG
/// CX_SCREEN=end_sim — the walkthrough's completion card over a demo encounter.
struct SimWalkthroughCompletionPreview: View {
    var body: some View {
        ZStack {
            SimEncounterView(store: MarketingDemo.store())
            Color.black.opacity(0.64).ignoresSafeArea()
            SimWalkthroughCompletionCard {}
                .frame(maxWidth: 360).frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 24)
        }
    }
}
#endif
