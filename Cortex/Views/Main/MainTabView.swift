import SwiftUI
import StoreKit

/// Release switches for features that are built but not shipping yet.
enum FeatureFlags {
    /// MCQ tab — hidden for this release (code kept). Flip to `true` to bring
    /// back the tab, its FAQ, the paywall row and the launch sync.
    static let mcqEnabled = false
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
    /// Set by Home's "See My Patient" — the Simulator tab opens that case.
    @State private var simDeepLink: SimCase?
    /// True while the visible tab shows a page that asks for the full screen
    /// (e.g. a case's detail page with its Start button at the bottom).
    @State private var hideTabBar = false

    @ViewBuilder private func tabContent<V: View>(_ i: Int, _ view: V) -> some View {
        if tab == i || visited.contains(i) {
            view
                .opacity(tab == i ? 1 : 0)
                .allowsHitTesting(tab == i)
                .zIndex(tab == i ? 1 : 0)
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

    var body: some View {
        // Explicitly observe the tour so the overlay re-renders when it activates
        // or advances — reads only inside modifier closures aren't tracked reliably.
        let _ = (coach.isActive, coach.index)
        return ZStack {
            tabContent(0, HomeDashboardView(store: simStore, onSeePatient: openPatient, coach: coach).trackScreen("Home"))
            tabContent(1, SimulatorView(store: simStore, coach: coach, deepLink: $simDeepLink).trackScreen("Simulator"))
            tabContent(2, PracticeView(coach: coach).trackScreen("Practice"))
            if FeatureFlags.mcqEnabled { tabContent(3, MCQView().trackScreen("MCQ")) }
            tabContent(4, MeView().trackScreen("Me"))
        }
        // Custom tab bar replaces the native TabView bar so each tab item is a
        // precise, anchorable spotlight target for the tour.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !hideTabBar || coach.isActive {
                CortexTabBar(selection: $tab, enabled: !coach.isActive)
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
            if active { withAnimation(.easeInOut(duration: 0.3)) { tab = coach.desiredTab; visited.insert(coach.desiredTab) } }
            // Onboarding finished OR skipped midway → always land on Home.
            else { withAnimation(.easeInOut(duration: 0.3)) { tab = 0; visited.insert(0) } }
        }
        // Start the tour once per signed-in user, after first layout settles.
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { _ = coach.startIfNeeded() }
        }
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
