import SwiftUI

// =============================================================================
// Cortex guided tour — a custom, Cortex-branded spotlight onboarding.
//
// Why custom (not SSCoachMarks): the tour must (1) switch tabs programmatically
// mid-sequence and recompute the spotlight after the switch, and (2) highlight
// tab-bar items. SSCoachMarks is a single-view-hierarchy, declarative library
// with one completion callback and can't target native tab items, so it can't
// drive this flow. This coordinator does, using SwiftUI anchor preferences so
// targets are real view references (no hardcoded coordinates), and a custom tab
// bar (see `CortexTabBar`) so each tab item is a precise, anchorable target.
// =============================================================================

/// The eleven anchorable targets of the tour. Each maps to one real view via
/// the `.coachTarget(_:)` modifier; the overlay resolves its on-screen rect.
enum CoachTarget: Hashable {
    case homeTab, simulatorTab, practiceTab, mcqTab, leagueTab, meTab          // custom tab bar
    case simFeatured                                          // Simulator "Solve the case"
    case simFirstBucket                                       // first Simulator Cases bucket
    case practiceFirstBucket                                  // first Clinical Cases bucket
    case leagueBadge                                          // League rank/badge section
    case levelCard                                            // Me level + score card
    case shopButton                                           // Me coins → Shop
    case goPro                                                // top bar GO PRO
    case homePatient                                          // Home random patient (title + See My Patient)
    case homeMakeCases                                        // Home "Make Your Own Cases" card
}

/// One tour step: which element to spotlight, which tab it lives on, and copy.
struct CoachStep {
    let target: CoachTarget
    let tab: Int
    let title: String
    let body: String
}

/// Collects the on-screen bounds of every `.coachTarget(_:)` in the subtree.
struct CoachAnchorKey: PreferenceKey {
    static let defaultValue: [CoachTarget: Anchor<CGRect>] = [:]
    static func reduce(value: inout [CoachTarget: Anchor<CGRect>],
                       nextValue: () -> [CoachTarget: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    /// Punch a hole (the `mask` content) out of this view.
    func reverseMask<M: View>(@ViewBuilder _ mask: () -> M) -> some View {
        self.mask {
            Rectangle().overlay { mask().blendMode(.destinationOut) }
        }
    }

    /// Register this view as a tour target. Uses anchor preferences, so the
    /// spotlight tracks the real view across device sizes / orientations.
    func coachTarget(_ id: CoachTarget) -> some View {
        anchorPreference(key: CoachAnchorKey.self, value: .bounds) { [id: $0] }
    }

    /// Register as a target only when `active` (e.g. only the first item in a list).
    func coachTargetIf(_ active: Bool, _ id: CoachTarget) -> some View {
        anchorPreference(key: CoachAnchorKey.self, value: .bounds) { active ? [id: $0] : [:] }
    }

    /// Tag a scrollable row with a coach target's id so a `ScrollViewReader` can
    /// `scrollTo` it. Applies `.id` only when non-nil, so non-target rows keep
    /// their normal `ForEach` identity.
    @ViewBuilder func coachScrollID(_ id: CoachTarget?) -> some View {
        if let id { self.id(id) } else { self }
    }
}

// MARK: - Auto-scroll bridge

/// Place INSIDE a `ScrollViewReader` to scroll the current coach target into view
/// when the tour asks (or when the hosting screen appears mid-tour). `owns` are
/// the targets this particular scroll view tagged with `.coachScrollID(_:)`.
struct CoachScrollProxy: View {
    @ObservedObject var tour: CoachTour
    let proxy: ScrollViewProxy
    let owns: Set<CoachTarget>

    var body: some View {
        Color.clear.frame(width: 0, height: 0).allowsHitTesting(false)
            .onChange(of: tour.scrollTick) { _, _ in scrollNow() }
            .onChange(of: tour.index) { _, _ in scrollNow() }
            // The screen may mount AFTER the tour already moved to its step
            // (first visit to a tab), so scroll on appear too.
            .onAppear { scrollNow() }
    }

    private func scrollNow() {
        guard tour.isActive, let t = tour.scrollTarget, owns.contains(t) else { return }
        withAnimation(.easeInOut(duration: 0.38)) { proxy.scrollTo(t, anchor: .center) }
    }
}

// MARK: - Coordinator

@MainActor
final class CoachTour: ObservableObject {
    /// Bump when the tour is meaningfully redesigned so it shows again once.
    static let version = 2
    private static let doneKey = "cx.coachTour.doneUserIds.v\(version)"

    @Published private(set) var isActive = false
    @Published private(set) var index = 0

    /// AMC exam mode shows its own, shorter tour (once per user).
    var examMode = false
    private var doneKey: String { examMode ? Self.examDoneKey : Self.doneKey }
    private static let examDoneKey = "cx.coachTour.exam.doneUserIds.v1"

    var steps: [CoachStep] { examMode ? examSteps : normalSteps }

    /// Exam mode: Simulator, Me, then Home last (the tour always ends on Home).
    let examSteps: [CoachStep] = [
        .init(target: .simulatorTab, tab: 1,
              title: "AMC stations",
              body: "AMC exam mode is on. Every station here is AMC-style: 2 minutes' reading, then 8 minutes of timed tasks, marked like the real exam."),
        .init(target: .simFeatured, tab: 1,
              title: "Start a station",
              body: "Read the stem, then take the history, ask the examiner for findings, explain results and counsel — the bell moves you on."),
        .init(target: .simFirstBucket, tab: 1,
              title: "Disciplines",
              body: "Stations are grouped like the AMC: Medicine, Surgery, Women's health, Paediatrics and Mental health."),
        .init(target: .meTab, tab: 4,
              title: "Your AMC progress",
              body: "Your pass rate, domain scores and the examiner's repeated feedback live here. Switch exam mode off any time in Me."),
        .init(target: .homeTab, tab: 0,
              title: "Home",
              body: "A new AMC station waits for you here every time you open Curion."),
        .init(target: .homePatient, tab: 0,
              title: "Your station",
              body: "Tap See My Patient to read the candidate information and start the station."),
    ]

    /// The onboarding steps — Simulator, Practice, then Home last so the tour
    /// always ends on the first tab (Me is not toured). In exact order.
    let normalSteps: [CoachStep] = [
        .init(target: .simulatorTab, tab: 1,
              title: "Simulator",
              body: "Welcome to Curion! Start your clinical learning journey here. Interact with AI-powered patients, take histories, investigate and manage clinical cases."),
        .init(target: .simFeatured, tab: 1,
              title: "Solve a case",
              body: "Start a complete clinical simulation. Take a history, perform examinations, order investigations and make your clinical decisions."),
        .init(target: .simFirstBucket, tab: 1,
              title: "Case categories",
              body: "Explore individual clinical cases organised into categories. Choose a case and put your clinical knowledge into practice."),
        .init(target: .practiceTab, tab: 2,
              title: "Practice",
              body: "Welcome to Practice! Access your permanent collection of clinical cases and solve them whenever you want."),
        .init(target: .practiceFirstBucket, tab: 2,
              title: "Clinical cases",
              body: "Browse and solve individual practice cases at your own pace. Build your knowledge across different medical disciplines."),
        .init(target: .homeTab, tab: 0,
              title: "Home",
              body: "Your starting point every day. Open Curion and a new patient is already waiting for you here."),
        .init(target: .homePatient, tab: 0,
              title: "Your random patient",
              body: "A random simulator case picked for you. Tap See My Patient to read their story, then take a history, examine, order tests, and make your diagnosis and treatment plan."),
        .init(target: .homeMakeCases, tab: 0,
              title: "Make your own cases",
              body: "Coming soon: build your own patient. Write their story, set the exam findings and results, then solve it like any other case."),
    ]

    var current: CoachStep? { steps.indices.contains(index) ? steps[index] : nil }
    /// True once past the final step — the completion card is showing.
    var showingCompletion: Bool { isActive && index >= steps.count }
    /// The tab that should be selected for the active index (Home while
    /// completing, so the user ends up on the first tab).
    var desiredTab: Int { current?.tab ?? 0 }

    /// The element the current step highlights — the id a hosting ScrollView
    /// scrolls into view before the spotlight reveals.
    var scrollTarget: CoachTarget? { current?.target }
    /// Bumped to ask whichever on-screen list owns the current target to bring it
    /// into view. Screens observe this through a `CoachScrollProxy` placed inside
    /// their `ScrollViewReader` (see `.coachScrollID(_:)`).
    @Published private(set) var scrollTick = 0
    func requestScroll() { scrollTick &+= 1 }

    // --- persistence (versioned, per authenticated user) ---
    private func doneUserIds() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: doneKey) ?? [])
    }
    private func markDone(_ userId: String) {
        var ids = doneUserIds(); ids.insert(userId)
        UserDefaults.standard.set(Array(ids), forKey: doneKey)
    }

    /// Start the tour for a signed-in user who hasn't completed this version.
    /// No-op before sign-in or if already seen. Returns whether it started.
    @discardableResult
    func startIfNeeded() -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["CX_DEMO"] != nil { return false }   // marketing captures
        #endif
        guard !isActive,
              SupabaseService.shared.isSignedIn,
              let uid = userId,
              !doneUserIds().contains(uid) else { return false }
        index = 0
        isActive = true
        return true
    }

    func next() {
        guard isActive else { return }
        if index < steps.count { index += 1 }   // steps.count == completion card
    }
    func back() { if isActive, index > 0 { index -= 1 } }

    /// Skip is treated as completion so the tour never auto-restarts.
    func skip() { finish() }

    /// End the tour and persist completion for this user.
    func finish() {
        if let uid = userId { markDone(uid) }
        isActive = false
        index = 0
    }

    private var userId: String? { SupabaseService.shared.userId }
}

// MARK: - Host modifier

extension View {
    /// Hosts the tour overlay above this content, resolving target anchors from
    /// the content's `.coachTarget(_:)` modifiers. Place on the root that
    /// contains the tab content AND the custom tab bar.
    func coachTourHost(_ tour: CoachTour) -> some View {
        // The overlay view OBSERVES the tour and gates its own visibility, because
        // this preference closure is only re-run when the anchors change — not
        // when `isActive` / `index` flip.
        overlayPreferenceValue(CoachAnchorKey.self) { anchors in
            // The GeometryReader itself must ignore the safe area so its coordinate
            // origin is the physical top-left — the SAME space the overlay draws in.
            // Otherwise `geo[anchor]` resolves against the safe-area origin while the
            // overlay paints from the physical top, shifting every spotlight up by the
            // top inset.
            GeometryReader { geo in
                CoachOverlayView(tour: tour, anchors: anchors, screen: geo.size, resolve: { geo[$0] })
            }
            .ignoresSafeArea()
        }
    }
}

// MARK: - Overlay

private struct CoachOverlayView: View {
    @ObservedObject var tour: CoachTour
    let anchors: [CoachTarget: Anchor<CGRect>]
    let screen: CGSize
    let resolve: (Anchor<CGRect>) -> CGRect
    @State private var cardHeight: CGFloat = 220

    // The spotlight is decoupled from the raw anchor so we can (a) wait for a tab
    // switch / scroll / layout to settle before showing it, and (b) animate it
    // smoothly rather than snapping. `displayRect` is what's actually painted.
    @State private var displayRect: CGRect? = nil        // animated cut-out (nil = full dim)
    @State private var latestRect: CGRect? = nil         // last resolved target rect (settled)
    @State private var ringOpacity: Double = 0
    @State private var tooltipOpacity: Double = 0
    @State private var settling = false                  // true while moving/scrolling to a target
    @State private var earliestReveal = Date()
    @State private var revealTask: Task<Void, Never>? = nil

    private let margin: CGFloat = 20
    private let gap: CGFloat = 16
    private let pad: CGFloat = 8                          // breathing room around a target

    /// The current step's on-screen target rect (nil until it's laid out).
    private var targetRect: CGRect? {
        tour.current.flatMap { anchors[$0.target] }.map(resolve)
    }

    var body: some View {
        Group {
            if tour.isActive { overlay } else { Color.clear.allowsHitTesting(false) }
        }
        .onAppear { if tour.isActive { enterTransition() } }
        .onChange(of: tour.isActive) { _, active in active ? enterTransition() : reset() }
        .onChange(of: tour.index) { _, _ in enterTransition() }
        // The anchor moves as the tab switches / list scrolls; track it and use
        // the stream of changes to detect when layout has settled.
        .onChange(of: targetRect) { _, new in
            latestRect = new
            onTargetMoved(new)
        }
    }

    private var overlay: some View {
        ZStack(alignment: .topLeading) {
            if tour.showingCompletion {
                // Full dim + centred completion card.
                Color.black.opacity(0.62).ignoresSafeArea()
                CoachCompletionCard { withAnimation(.easeInOut(duration: 0.25)) { tour.finish() } }
                    .frame(maxWidth: 360)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 24)
            } else {
                // 1) Dimmed backdrop with a rounded cut-out over the target. A
                // full-screen tap catcher so underlying controls never fire.
                // While settling, `displayRect` is nil/collapsed → full dim (no
                // misplaced hole).
                Color.black.opacity(0.62)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { /* swallow taps on the backdrop */ }
                    .reverseMask {
                        if let r = displayRect {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .frame(width: r.width, height: r.height)
                                .position(x: r.midX, y: r.midY)
                        }
                    }

                // 2) A crisp ring around the cut-out.
                if let r = displayRect {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(CX.mustard, lineWidth: 3)
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                        .opacity(ringOpacity)
                        .allowsHitTesting(false)
                }

                // 3) The branded tooltip card — positioned off the SETTLED rect
                // and faded in, so it never slides across the screen.
                tooltip
                    .frame(width: screen.width - margin * 2)
                    .background(HeightReader(height: $cardHeight))
                    .offset(x: margin, y: tooltipY)
                    .opacity(tooltipOpacity)
            }
        }
    }

    // MARK: Geometry

    /// Corner radius keyed off the settled target's natural size (so the iris
    /// opens with the right rounding even while `displayRect` is still growing).
    private var cornerRadius: CGFloat {
        let base = (latestRect ?? displayRect).map { $0.insetBy(dx: -pad, dy: -pad) }
        guard let r = base, r.width > 1 else { return 18 }
        // Circular for small, square-ish targets (e.g. the round play button).
        if abs(r.width - r.height) < 14, min(r.width, r.height) < 84 { return min(r.width, r.height) / 2 }
        return 18
    }

    /// Tooltip Y: opposite side of the target; centred when the target is unknown.
    private var tooltipY: CGFloat {
        let safeTop: CGFloat = 60, safeBottom: CGFloat = 40
        guard let r = latestRect?.insetBy(dx: -pad, dy: -pad) else {
            return max(safeTop, (screen.height - cardHeight) / 2)
        }
        let below = r.midY < screen.height / 2
        let raw = below ? (r.maxY + gap) : (r.minY - gap - cardHeight)
        return min(max(raw, safeTop), screen.height - cardHeight - safeBottom)
    }

    // MARK: Settle → reveal

    /// A new step (or the tour starting): hide the spotlight, ask the host to
    /// scroll the target into view, then reveal once everything has settled.
    private func enterTransition() {
        guard tour.isActive, !tour.showingCompletion else { reset(); return }
        settling = true
        earliestReveal = Date().addingTimeInterval(0.42)   // cover tab-switch (0.3s) + scroll
        withAnimation(.easeInOut(duration: 0.16)) {
            ringOpacity = 0
            tooltipOpacity = 0
            // Collapse the current hole to its own centre so the dim closes up
            // cleanly instead of the spotlight sliding to the next element.
            if let r = displayRect { displayRect = CGRect(x: r.midX, y: r.midY, width: 0, height: 0) }
        }
        tour.requestScroll()
        latestRect = targetRect
        scheduleReveal(after: 0.42)
    }

    /// The resolved target rect moved.
    private func onTargetMoved(_ new: CGRect?) {
        if settling {
            // Still animating in (scroll/tab/layout) — keep waiting until it
            // stabilises (resets the debounce on every change).
            scheduleReveal(after: 0.16)
        } else if ringOpacity > 0, let r = new {
            // Same step, layout shifted (rotation / dynamic type) — glide to it.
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
            if remaining > 0.01 { scheduleReveal(after: remaining); return }   // honour min settle
            reveal()
        }
    }

    /// Everything has settled — iris-open the spotlight in place and fade the
    /// tooltip in.
    private func reveal() {
        settling = false
        guard tour.isActive, !tour.showingCompletion else { return }
        guard let base = latestRect else {
            withAnimation(.easeInOut(duration: 0.25)) { tooltipOpacity = 1 }   // no target → centred tooltip
            return
        }
        let full = base.insetBy(dx: -pad, dy: -pad)
        displayRect = CGRect(x: full.midX, y: full.midY, width: 0, height: 0)  // collapsed at new centre (invisible)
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

    private var tooltip: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(tour.index + 1) / \(tour.steps.count)")
                    .font(.system(size: 11, weight: .bold)).kerning(1.2).foregroundStyle(CX.orange)
                Spacer()
                Button { withAnimation(.easeInOut(duration: 0.25)) { tour.skip() } } label: {
                    Text("Skip").font(CX.label(13)).foregroundStyle(CX.navySoft)
                }
            }
            Text(tour.current?.title ?? "")
                .font(CX.title(22)).foregroundStyle(CX.navy)
            Text(tour.current?.body ?? "")
                .font(CX.body(15)).foregroundStyle(CX.navySoft)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if tour.index > 0 {
                    Button { withAnimation(.easeInOut(duration: 0.25)) { tour.back() } } label: {
                        Text("Back").font(CX.heading(16)).foregroundStyle(CX.navy)
                            .frame(maxWidth: .infinity).padding(.vertical, 13)
                            .background(CX.paper, in: Capsule())
                            .overlay(Capsule().stroke(CX.ink, lineWidth: 1.5))
                    }
                }
                Button { withAnimation(.easeInOut(duration: 0.28)) { tour.next() } } label: {
                    Text(tour.index == tour.steps.count - 1 ? "Finish" : "Next")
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

/// "Your casebook": a manila folder opens and three patient files fan out of it
/// while Dr. Vix stands beside them thinking (Doctor_Thinking.riv). Then three
/// step tiles (Talk / Examine / Diagnose) and the CTA.
private struct CoachCompletionCard: View {
    var onDone: () -> Void
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let files: [(img: String, specialty: String, complaint: String, angle: Double, y: CGFloat)] = [
        ("sim-woman", "CARDIOLOGY", "Chest tightness", -8, 10),
        ("sim-man", "NEUROLOGY", "Sudden headache", 3, 62),
        ("sim-woman-mid", "RESPIRATORY", "Short of breath", -3, 114),
    ]
    private let steps: [(k: String, v: String, c: Color)] = [
        ("STEP 1", "Talk", CX.tomato), ("STEP 2", "Examine", CX.blue), ("STEP 3", "Diagnose", CX.olive),
    ]
    private static let folderBack = Color(hex: 0xE8C27A)
    private static let folderFront = Color(hex: 0xF0CF8E)
    private static let fileFill = Color.dyn(0xFFFFFF, 0x2B1D35)
    private static let panel = Color.dyn(0xDCE8F2, 0x22324A)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            casebook
            Text("You're all set!").font(CX.title(26)).foregroundStyle(CX.navy)
                .padding(.top, 14)
            Text("Your casebook is open. Pick a patient, solve the case and build your score.")
                .font(CX.body(14)).foregroundStyle(CX.navySoft)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            HStack(spacing: 8) {
                ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.k).font(.system(size: 9, weight: .heavy)).tracking(1.1).opacity(0.8)
                        Text(s.v).font(CX.serif(18, .bold)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(CX.cream)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(s.c, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .opacity(shown ? 1 : 0).offset(y: shown ? 0 : 14)
                    .animation(.easeOut(duration: 0.35).delay(1.2 + Double(i) * 0.15), value: shown)
                }
            }
            .padding(.top, 12)
            Button(action: onDone) {
                Text("Let's get started").font(CX.heading(18)).foregroundStyle(CX.onCta)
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
    }

    /// Folder back + tab, three fanned patient files, folder front pocket, and
    /// Dr. Vix (thinking) on the right.
    private var casebook: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Self.folderBack)
                .frame(width: 196, height: 180).offset(x: 12, y: 48)
            UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8)
                .fill(Self.folderBack)
                .frame(width: 80, height: 24)
                .offset(x: 12, y: 32)
            ForEach(Array(files.enumerated()), id: \.offset) { i, f in
                HStack(spacing: 8) {
                    Image(f.img).resizable().scaledToFill()
                        .frame(width: 40, height: 40)
                        .background(CX.sand).clipShape(Circle())
                    VStack(alignment: .leading, spacing: 1) {
                        Text(f.specialty).font(.system(size: 9, weight: .heavy)).tracking(1.0).foregroundStyle(CX.tomato)
                        Text(f.complaint).font(CX.serif(15)).foregroundStyle(CX.ink)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                }
                .padding(7)
                .frame(width: 172)
                .background(Self.fileFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: CX.inkFixed.opacity(0.15), radius: 7, y: 6)
                .rotationEffect(.degrees(f.angle))
                .offset(x: 22, y: f.y + 8 + (shown ? 0 : 60))
                .opacity(shown ? 1 : 0)
                .animation(.spring(response: 0.5, dampingFraction: 0.75).delay(0.5 + Double(i) * 0.25), value: shown)
            }
            UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 14, bottomTrailingRadius: 14, topTrailingRadius: 6)
                .fill(Self.folderFront)
                .frame(width: 196, height: 64)
                .overlay {
                    Text("MY CASEBOOK").font(.system(size: 11, weight: .heavy)).tracking(2)
                        .foregroundStyle(Color(hex: 0x9A6A14).opacity(0.75))
                }
                .shadow(color: .black.opacity(0.08), radius: 5, y: -4)
                .offset(x: 12, y: 174)
        }
        .frame(maxWidth: .infinity, minHeight: 244, maxHeight: 244, alignment: .topLeading)
        // Same pale-blue panel as the simulator card's "Your toolkit" header.
        .background(Self.panel, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        // Dr. Vix is NOT clipped: he stands on the panel and his head rises over
        // the card's top edge, matching the simulator end card.
        .overlay(alignment: .bottomTrailing) {
            DoctorFigure("Doctor_Thinking", height: 296)
                .offset(x: 34, y: -2)
        }
    }
}

// MARK: - Custom Cortex tab bar

/// Replaces the native TabView bar so each tab item is a precise, anchorable
/// spotlight target. Visual behaviour matches the previous bar.
struct CortexTabBar: View {
    @Binding var selection: Int
    /// Disabled while the tour drives navigation (the overlay also blocks taps).
    var enabled: Bool = true
    /// AMC exam mode: Home · Simulator · Me (no Practice).
    var examMode: Bool = false
    @Namespace private var pill

    /// `tag` is the tab index in MainTabView (fixed, so hiding a tab doesn't
    /// shift the others).
    private var items: [(tag: Int, icon: String, label: String, target: CoachTarget)] {
        [
            (0, "house.fill", "Home", .homeTab),
            (1, "waveform", "Simulator", .simulatorTab),
            (2, "stethoscope", "Practice", .practiceTab),
            (3, "checklist", "MCQ", .mcqTab),
            (4, "pawprint.fill", "Me", .meTab),
        ].filter { ($0.tag != 3 || FeatureFlags.mcqEnabled) && !(examMode && ($0.tag == 2 || $0.tag == 3)) }
    }

    /// Floating ink capsule; the selected tab sits in a cream pill (icon + label)
    /// that slides between items.
    var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.tag) { item in
                let i = item.tag
                let on = selection == i
                Button {
                    if enabled {
                        if selection != i { Feedback.play(.tabChanged) }
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { selection = i }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: item.icon)
                            .font(.system(size: 18, weight: .semibold))
                            .symbolEffect(.bounce, value: on)
                        if on {
                            Text(item.label)
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize()
                                .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
                        }
                    }
                    .foregroundStyle(on ? CX.inkFixed : CX.cream.opacity(0.85))
                    .padding(.horizontal, on ? 16 : 0)
                    .frame(maxWidth: on ? nil : .infinity)
                    .frame(height: 50)
                    .background {
                        if on {
                            Capsule(style: .continuous).fill(CX.cream)
                                .matchedGeometryEffect(id: "pill", in: pill)
                        }
                    }
                    .contentShape(Capsule())
                    .coachTarget(item.target)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.label)
            }
        }
        .padding(6)
        .background(Capsule(style: .continuous).fill(CX.inkFill))
        .overlay(Capsule(style: .continuous).strokeBorder(CX.tileEdge, lineWidth: 1))
        .shadow(color: CX.inkFixed.opacity(0.28), radius: 16, y: 8)
        .padding(.horizontal, 22)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }
}

#if DEBUG
/// CX_SCREEN=end_home — the tour's completion card on its dimmed backdrop.
struct CoachCompletionPreview: View {
    var body: some View {
        ZStack {
            MainTabView()
            Color.black.opacity(0.62).ignoresSafeArea()
            CoachCompletionCard {}
                .frame(maxWidth: 360).frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 24)
        }
    }
}
#endif
