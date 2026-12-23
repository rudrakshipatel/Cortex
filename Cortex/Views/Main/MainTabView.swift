import SwiftUI
import StoreKit

/// Release switches for features that are built but not shipping yet.
enum FeatureFlags {
    /// MCQ tab — hidden for this release (code kept). Flip to `true` to bring
    /// back the tab, its FAQ, the paywall row and the launch sync.
    static let mcqEnabled = false
    /// AMC exam mode (Me ▸ Exam mode, onboarding "AMC Clinical"). Backend deployed
    /// 2026-12-20. ON in test (Debug) builds so it can be tried on a device from
    /// Xcode; OFF in App Store (Release) builds until the owner says to release it.
    static var examModeEnabled: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }
}

extension AppState {
    /// The whole app switches to AMC stations (Home · Simulator · Me).
    var amcExamActive: Bool {
        return FeatureFlags.examModeEnabled && examMode.isAMC
    }
}

struct MainTabView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: ContentStore
    @State private var tab = 0
    /// Tabs visited at least once are kept alive (hidden) so their state (and the
    /// per-tab stores) survive switching — mirroring the old `TabView` behaviour,
    /// while letting the guided tour drive navigation and highlight tab items.
    @State private var visited: Set<Int> = [0]
    /// The SINGLE case cover shown over the tabs — used by shared "challenge"
    /// links. There must be only one: multiple `.fullScreenCover`s in the
    /// hierarchy fight and swallow each other.
    @StateObject private var presenter = CasePresenter()
    /// The custom Cortex-branded guided tour (see CoachTour.swift).
    @StateObject private var coach = CoachTour()
    @State private var linkFailed = false
    /// The Simulator's data, shared by the Home and Simulator tabs.
    @StateObject private var simStore = SimulatorStore()
    /// AMC exam mode's stations + attempts (separate from the simulator).
    @StateObject private var amcStore = AMCStore()
    /// Set by Home's AMC card — the Simulator tab opens that station.
    @State private var amcDeepLink: AMCStation?
    /// Set by Home's "See My Patient" — the Simulator tab opens that case.
    @State private var simDeepLink: SimCase?
    /// True while the visible tab shows a page that asks for the full screen
    /// (e.g. a case's detail page with its Start button at the bottom).
    @State private var hideTabBar = false
    /// Widget taps (see WidgetRoute) and the data the widgets show.
    @ObservedObject private var widgetRouter = WidgetRouter.shared
    @Environment(\.scenePhase) private var scenePhase

    @ViewBuilder private func tabContent<V: View>(_ i: Int, _ view: V) -> some View {
        if tab == i || visited.contains(i) {
            view
                .opacity(tab == i ? 1 : 0)
                .allowsHitTesting(tab == i)
                // A hidden tab stays alive but must not keep animating unseen.
                .environment(\.cxAnimationsLive, tab == i)
                .zIndex(tab == i ? 1 : 0)
                // Tabs swap instantly, like a native tab bar; only the pill in the
                // bar slides. Cross-fading two full screens left half-faded "ghost"
                // screens on top of each other when tabs were tapped quickly
                // (2026-12-15 report), and was the most expensive frame to draw.
                .animation(nil, value: tab)
                // Only the visible tab may hide the bar.
                .transformPreference(HideTabBarKey.self) { if tab != i { $0 = false } }
        }
    }

    /// Home → "See My Patient": switch to the Simulator tab, then push the case's
    /// existing detail page there (after the tab has appeared).
    private func openPatient(_ c: SimCase) {
        visited.insert(1)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { tab = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { simDeepLink = c }
    }

    private func openStation(_ s: AMCStation) {
        visited.insert(1)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { tab = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { amcDeepLink = s }
    }

    private func syncWidgets() { WidgetSync.update(app: app, sim: simStore) }

    private func go(_ t: Int) {
        visited.insert(t)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { tab = t }
    }

    /// A widget was tapped: open the matching existing screen.
    private func handle(_ route: WidgetRoute) {
        widgetRouter.pending = nil
        WidgetRouter.debugLog("handle \(route) (tour active: \(coach.isActive))")
        guard !coach.isActive else { return }   // never interrupt the guided tour
        switch route {
        case .home:      go(0)
        case .simulator:
            simDeepLink = nil            // land on the Simulator home, not a case left open earlier
            go(1)
        case .practice:  go(app.amcExamActive ? 0 : 2)   // no Practice tab in exam mode
        case .me:        go(4)
        case .simSpecialty(let name):
            if app.amcExamActive { amcDeepLink = nil; go(1); return }
            Task {
                if simStore.cases.isEmpty { await simStore.loadCases() }
                // Mid-encounter: never pull the player out of their patient.
                guard simStore.activeCase == nil else { go(1); return }
                // Only cases from THIS specialty, bucketed exactly like the Simulator tab.
                let pool = simStore.cases.filter { $0.specialty == name }
                guard !pool.isEmpty else { simDeepLink = nil; go(1); return }
                // Prefer one the player can play and hasn't solved yet. A Pro-locked
                // case still opens its detail page, whose Start button shows the paywall.
                let playable = pool.filter { app.isSimCaseUnlocked(isFree: $0.isFree) }
                let fresh = playable.filter { !app.isSimCaseSolved($0.id) }
                guard let pick = fresh.randomElement() ?? playable.randomElement() ?? pool.randomElement() else { return }
                simDeepLink = nil        // close any case page already open first
                openPatient(pick)
            }
        case .simCase(let id):
            if app.amcExamActive { go(0); return }
            Task {
                if simStore.cases.isEmpty { await simStore.loadCases() }
                guard let c = simStore.cases.first(where: { $0.id == id }) else { go(1); return }
                // Same rule as Home's card: locked cases stay behind Pro.
                if app.isSimCaseUnlocked(isFree: c.isFree) { openPatient(c) } else { go(0) }
            }
        }
    }

    var body: some View {
        // Explicitly observe the tour so the overlay re-renders when it activates
        // or advances — reads only inside modifier closures aren't tracked reliably.
        let _ = (coach.isActive, coach.index)
        return ZStack {
            tabContent(0, HomeDashboardView(store: simStore, onSeePatient: openPatient, coach: coach,
                                            amc: amcStore, onSeeStation: openStation).trackScreen("Home"))
            if app.amcExamActive {
                tabContent(1, AMCSimulatorView(amc: amcStore, coach: coach, deepLink: $amcDeepLink).trackScreen("AMC Simulator"))
            } else {
                tabContent(1, SimulatorView(store: simStore, coach: coach, deepLink: $simDeepLink).trackScreen("Simulator"))
                tabContent(2, PracticeView(coach: coach).trackScreen("Practice"))
            }
            if FeatureFlags.mcqEnabled { tabContent(3, MCQView().trackScreen("MCQ")) }
            tabContent(4, MeView().trackScreen("Me"))
        }
        // Custom tab bar replaces the native TabView bar so each tab item is a
        // precise, anchorable spotlight target for the tour.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !hideTabBar || coach.isActive {
                CortexTabBar(selection: $tab, enabled: !coach.isActive, examMode: app.amcExamActive)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onPreferenceChange(HideTabBarKey.self) { v in
            withAnimation(.easeInOut(duration: 0.25)) { hideTabBar = v }
        }
        // The spotlight overlay sits above the tab content AND the bar.
        .coachTourHost(coach)
        .tint(CX.ink)
        .onChange(of: tab) { _, t in visited.insert(t) }
        // The tour drives navigation: switch tab before the next spotlight shows.
        .onChange(of: coach.index) { _, _ in
            if coach.isActive { withAnimation(.easeInOut(duration: 0.3)) { tab = coach.desiredTab; visited.insert(coach.desiredTab) } }
        }
        .onChange(of: coach.isActive) { _, active in
            RateUsCenter.shared.mainReady = !active
            if active { withAnimation(.easeInOut(duration: 0.3)) { tab = coach.desiredTab; visited.insert(coach.desiredTab) } }
            // Onboarding finished OR skipped midway → always land on Home.
            else { withAnimation(.easeInOut(duration: 0.3)) { tab = 0; visited.insert(0) } }
        }
        // Start the tour once per signed-in user, after first layout settles.
        // Exam mode switched on/off: never sit on the hidden Practice tab, and
        // show the shorter exam-mode tour once.
        .onChange(of: app.amcExamActive) { _, on in
            coach.examMode = on
            if on && tab == 2 { go(0) }
            if on { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { _ = coach.startIfNeeded() } }
        }
        .onAppear {
            #if DEBUG
            // Local AMC preview: start in AMC exam mode (on this device only).
            if AMCDemo.on && !app.examMode.isAMC {
                let month = ExamModeState.monthFormatter.string(from: Calendar.current.date(byAdding: .month, value: 4, to: Date()) ?? Date())
                app.examMode = ExamModeState(on: true, exam: ExamModeState.amc, month: month)
            }
            #endif
            coach.examMode = app.amcExamActive
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { _ = coach.startIfNeeded() }
            // Rate-us banner may show once the tab UI is up and no tour is running.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { RateUsCenter.shared.mainReady = !coach.isActive }
            syncWidgets()
            if let r = widgetRouter.pending { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { handle(r) } }
        }
        .onChange(of: widgetRouter.pending) { _, r in if let r { handle(r) } }
        // Keep the widgets' snapshot in step with what the app shows.
        .onChange(of: scenePhase) { _, p in if p != .active { syncWidgets() } }
        .onChange(of: simStore.homeFeaturedId) { _, _ in syncWidgets() }
        .onChange(of: simStore.cases.count) { _, _ in syncWidgets() }
        .onChange(of: app.solvedSimCaseIDs) { _, _ in syncWidgets() }
        .onChange(of: app.isPro) { _, _ in syncWidgets() }
        // A case link a friend shared. Open it from what's already downloaded;
        // if this device hasn't got that case yet, pull the content feed once
        // and try again (a brand-new install lands here before its first sync).
        .onChange(of: app.pendingLink) { _, link in
            guard case .caseInvite(_, let id)? = link else { return }
            if let c = store.clinicalCase(serverId: id) {
                presenter.present(c, onDismiss: { app.surfaceQueuedSetback() })
                app.pendingLink = nil
            } else {
                Task {
                    await SupabaseService.shared.syncContent(into: store)
                    if let c = store.clinicalCase(serverId: id) {
                        presenter.present(c, onDismiss: { app.surfaceQueuedSetback() })
                    } else { linkFailed = true }
                    app.pendingLink = nil
                }
            }
        }
        // ONE cover for both entry points. Chaining two `.fullScreenCover`
        // modifiers on the same view makes SwiftUI honour only one of them, and
        // the conflict also swallows presentations attempted by the tabs inside
        // (it stopped Home's "Solve daily case" from opening anything).
        .fullScreenCover(item: $presenter.request, onDismiss: { presenter.didDismiss() }) { req in
            CaseFlow(clinicalCase: req.clinicalCase, consumesLife: req.consumesLife, onFinish: req.onFinish)
        }
        .alert("Case unavailable", isPresented: $linkFailed) {
            Button("OK") {}
        } message: {
            Text("That case isn't available on your account yet. Pull down to refresh, or try again once it's published.")
        }
        // Commiserate after a setback (lost streak / league demotion). Shown once;
        // queued behind any case cover so it appears when the player is back here.
        .sheet(item: $app.pendingSetback) { SetbackSheet(info: $0).trackScreen("Setback") }
        // One-time Pro paywall, shown right after the user solves their first case
        // (any practice or simulator case). The case cover has closed by now, so
        // this presents cleanly on the tabs.
        .fullScreenCover(isPresented: $app.showFirstCasePaywall) {
            CurionPaywall(onClose: { app.showFirstCasePaywall = false })
                .trackScreen("First Case Paywall")
        }
    }
}

/// A pushed page sets this (via `.hidesCortexTabBar()`) to hide the bottom tab
/// bar while it's on screen; it comes back when the page is popped.
struct HideTabBarKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension View {
    func hidesCortexTabBar() -> some View { preference(key: HideTabBarKey.self, value: true) }
}

/// Drives the single case cover over the tabs. Any tab (or a notification / link)
/// asks it to present a case, passing the per-case behaviour — whether it costs
/// energy, what to do when the case finishes, and what to run once the cover is
/// gone. Keeping ONE cover avoids the multi-`fullScreenCover` conflict that used
/// to swallow Home's "Solve daily case".
@MainActor
final class CasePresenter: ObservableObject {
    struct Request: Identifiable {
        let id = UUID()
        let clinicalCase: ClinicalCase
        var consumesLife: Bool = false
        var onFinish: (Bool) -> Void = { _ in }
    }
    @Published var request: Request?
    private var pendingDismiss: (() -> Void)?

    func present(_ c: ClinicalCase, consumesLife: Bool = false,
                 onFinish: @escaping (Bool) -> Void = { _ in },
                 onDismiss: @escaping () -> Void = {}) {
        pendingDismiss = onDismiss
        request = Request(clinicalCase: c, consumesLife: consumesLife, onFinish: onFinish)
    }

    /// Called by the cover's `onDismiss`; runs the presenting caller's cleanup.
    func didDismiss() { let d = pendingDismiss; pendingDismiss = nil; d?() }
}

// MARK: - Shared top bar (GO PRO)
struct TopBar: View {
    @EnvironmentObject var app: AppState
    @State private var showPro = false
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                // Brand wordmark, top-left on every tab.
                OnbWordmark(size: 26)
                Spacer(minLength: 8)
                // AI credit balance (hidden until credits are on): same capsule as PRO.
                CreditsTile()
                // Subscribers see an ink "PRO" badge with white text; everyone else the
                // ink "GO PRO" upsell. Both open the sheet (subscribe / manage).
                Button { showPro = true } label: {
                    Text(app.isPro ? "PRO" : "GO PRO").font(CX.label(14)).kerning(0.8)
                        .foregroundStyle(CX.onCta)
                        .padding(.horizontal, 14).frame(height: topBarPillHeight)
                        .background(CX.cta, in: Capsule())
                }
                .coachTarget(.goPro)
            }
            // Below 100 credits: red "Only N credits left · Top up" banner.
            LowCreditsBanner()
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .sheet(isPresented: $showPro) { GoProSheet() }
        .onAppear { app.refreshForNewDay() }
    }

}

// MARK: - Go Pro sheet

/// Opened from the PRO button and every locked feature. Free players get the
/// Curion Pro paywall; Pro players get their subscription status + manage.
struct GoProSheet: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var store: StoreManager

    var body: some View {
        Group {
            if store.isPro {
                ProMemberView(onClose: { dismiss() })
            } else {
                CurionPaywall(onClose: { dismiss() })
            }
        }
        .trackScreen("GoPro Paywall")
    }
}
