import SwiftUI
import StoreKit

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
            tabContent(0, HomeDashboardView(store: simStore, onSeePatient: openPatient).trackScreen("Home"))
            tabContent(1, SimulatorView(store: simStore, coach: coach, deepLink: $simDeepLink).trackScreen("Simulator"))
            tabContent(2, PracticeView(coach: coach).trackScreen("Practice"))
            tabContent(3, MCQView().trackScreen("MCQ"))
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
            // Onboarding done → land on the Simulator (sim-case) main page.
            else { withAnimation(.easeInOut(duration: 0.3)) { tab = 1; visited.insert(1) } }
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
            AppBackground { ProPaywallScreen(onDone: { app.showFirstCasePaywall = false }) }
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
        HStack(spacing: 10) {
            // AI credit balance (top-left), styled exactly like the PRO tile.
            CreditsTile()
            Spacer(minLength: 8)
            // Subscribers see an ink "PRO" badge with white text; everyone else the
            // ink "GO PRO" upsell. Both open the sheet (subscribe / manage).
            Button { showPro = true } label: {
                Text(app.isPro ? "PRO" : "GO PRO").font(CX.label(14)).kerning(0.8)
                    .foregroundStyle(app.isPro ? Color.white : CX.cream)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(CX.ink, in: Capsule())
            }
            .coachTarget(.goPro)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .sheet(isPresented: $showPro) { GoProSheet() }
        .onAppear { app.refreshForNewDay() }
    }

}

// MARK: - Go Pro upsell
struct GoProSheet: View {
    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) private var openURL
    @EnvironmentObject var store: StoreManager
    @State private var selectedID: String?
    @State private var working = false
    @State private var message: String?

    var body: some View {
        AppBackground {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    VixClip(anim: .wave, size: 150, fallback: .hero).padding(.top, 16)
                    Text("GO PRO").font(CX.title(34)).foregroundStyle(CX.navy)
                    Text("Serious Training for Serious Clinicians.")
                        .font(CX.heading(18)).foregroundStyle(CX.navy).multilineTextAlignment(.center)

                    comparisonCard

                    if store.isPro {
                        proActiveCard
                    } else {
                        planPicker
                        subscribeButton
                        redeemCouponButton
                        Button("Restore Purchases") { Task { await restore() } }
                            .font(CX.label(14)).foregroundStyle(CX.teal).disabled(working)
                        Text("Auto-renewable subscription. Payment is charged to your Apple ID at confirmation. It renews automatically unless cancelled at least 24 hours before the period ends; manage or cancel anytime in Settings.")
                            .font(CX.label(11)).foregroundStyle(CX.navySoft).multilineTextAlignment(.center)
                        HStack(spacing: 8) {
                            Button("Terms of Use") { openURL(CX.termsURL) }
                            Text("·").foregroundStyle(CX.navySoft)
                            Button("Privacy Policy") { openURL(CX.privacyURL) }
                        }
                        .font(CX.label(12).weight(.semibold)).foregroundStyle(CX.teal)
                    }

                    if let message {
                        Text(message).font(CX.label(13)).foregroundStyle(CX.orange).multilineTextAlignment(.center)
                    }
                    Button("No thanks") { dismiss() }
                        .font(CX.label(15)).foregroundStyle(CX.navySoft).padding(.top, 2)
                }
                .padding(.horizontal, 22).padding(.bottom, 24)
            }
        }
        .onAppear { selectedID = selectedID ?? orderedPlans.first?.id }
        .trackScreen("GoPro Paywall")
        .onChange(of: store.plans.count) { _, _ in
            if selectedID == nil { selectedID = orderedPlans.first?.id }
        }
    }

    // MARK: Pieces

    @ViewBuilder private var planPicker: some View {
        if store.plans.isEmpty {
            CXCard {
                VStack(spacing: 8) {
                    if store.loadFailed {
                        Text("Plans are unavailable right now.").font(CX.body(15)).foregroundStyle(CX.navy)
                        Text("Check your connection and try again later.").font(CX.label(12)).foregroundStyle(CX.navySoft)
                    } else {
                        ProgressView().tint(CX.teal)
                        Text("Loading plans…").font(CX.label(13)).foregroundStyle(CX.navySoft)
                    }
                }.frame(maxWidth: .infinity).padding(.vertical, 8)
            }
        } else {
            VStack(spacing: 10) {
                ForEach(orderedPlans) { plan in
                    planRow(plan)
                }
            }
        }
    }

    /// Plans with the yearly plan shown first (above monthly).
    private var orderedPlans: [ProPlan] {
        store.plans.sorted { ($0.isAnnual ? 0 : 1) < ($1.isAnnual ? 0 : 1) }
    }

    private func planRow(_ plan: ProPlan) -> some View {
        let isSelected = selectedID == plan.id
        return Button { selectedID = plan.id } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22)).foregroundStyle(isSelected ? CX.mustard : CX.hairline)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(plan.title).font(CX.heading(17)).foregroundStyle(isSelected ? CX.cream : CX.navy)
                        if plan.isAnnual {
                            Text("BEST VALUE").font(CX.label(10)).foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(CX.tomato, in: Capsule())
                        }
                    }
                    // Annual plan: lead with the per-month equivalent, and state the
                    // real (yearly) billing underneath so it's clear and accurate.
                    if plan.isAnnual, let perMonth = plan.monthlyEquivalentString {
                        Text("\(perMonth) / month").font(CX.body(14)).foregroundStyle(isSelected ? CX.cream.opacity(0.75) : CX.navySoft)
                        Text("billed yearly at \(plan.priceString)").font(CX.label(12)).foregroundStyle(isSelected ? CX.cream.opacity(0.75) : CX.navySoft)
                    } else {
                        Text(plan.periodLabel).font(CX.body(14)).foregroundStyle(isSelected ? CX.cream.opacity(0.75) : CX.navySoft)
                    }
                    if let trial = plan.trialLabel {
                        Text("✨ \(trial), then renews").font(CX.label(12)).foregroundStyle(isSelected ? CX.mustard : CX.teal)
                    }
                }
                Spacer()
                // Annual: headline the per-month price; monthly: its own price.
                if plan.isAnnual, let perMonth = plan.monthlyEquivalentString {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(perMonth).font(CX.serif(20)).foregroundStyle(isSelected ? CX.cream : CX.navy)
                        Text("/mo").font(CX.label(11)).foregroundStyle(isSelected ? CX.cream.opacity(0.75) : CX.navySoft)
                    }
                } else {
                    Text(plan.priceString).font(CX.serif(20)).foregroundStyle(isSelected ? CX.cream : CX.navy)
                }
            }
            .padding(16)
            .background(isSelected ? CX.ink : CX.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isSelected ? .clear : CX.hairline, lineWidth: 1.5))
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isSelected)
        }.buttonStyle(.plain)
    }

    private var selectedPlan: ProPlan? { store.plans.first { $0.id == selectedID } }

    private var subscribeButton: some View {
        let cta = selectedPlan?.trialLabel != nil ? "Start Free Trial" : "Subscribe"
        return Button { Task { await subscribe() } } label: {
            HStack(spacing: 8) {
                if working { ProgressView().tint(.white) }
                Text(working ? "Processing…" : cta)
            }
            .font(CX.heading(18)).foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            .background(CX.tealButton, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(working || store.plans.isEmpty)
        .opacity(store.plans.isEmpty ? 0.5 : 1)
    }

    /// Opens Apple's offer-code redemption sheet (Option A). After the user
    /// redeems, RevenueCat's customerInfo stream flips `isPro` and this sheet
    /// switches to the "You're Pro" state automatically.
    private var redeemCouponButton: some View {
        VStack(spacing: 5) {
            Button { store.redeemCode() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "ticket.fill")
                    Text("Redeem a coupon code")
                }
                .font(CX.heading(16)).foregroundStyle(CX.ink)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(CX.card, in: Capsule())
                .overlay(Capsule().stroke(CX.ink, lineWidth: 1.5))
            }
            .buttonStyle(PressStyle())
            Text("Got a coupon? Redeem it for a free month of Pro.")
                .font(CX.label(11)).foregroundStyle(CX.navySoft).multilineTextAlignment(.center)
        }
    }

    private var cancelled: Bool { store.isPro && !store.proWillRenew }

    private var proActiveCard: some View {
        VStack(spacing: 14) {
            CXCard(borderColor: cancelled ? CX.orange : CX.teal) {
                VStack(spacing: 8) {
                    Image(systemName: cancelled ? "clock.badge.xmark.fill" : "checkmark.seal.fill")
                        .font(.system(size: 34)).foregroundStyle(cancelled ? CX.orange : CX.teal)
                    Text(cancelled ? "Subscription cancelled" : "You're Pro! 🎉")
                        .font(CX.heading(20)).foregroundStyle(CX.navy)
                    if cancelled {
                        Text("It won't renew. You keep Pro\(expiryClause).")
                            .font(CX.body(14)).foregroundStyle(CX.navySoft).multilineTextAlignment(.center)
                    } else {
                        Text("All advanced cases and mentor reasoning are unlocked.")
                            .font(CX.body(14)).foregroundStyle(CX.navySoft).multilineTextAlignment(.center)
                    }
                }.frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            Button { manageSubscriptions() } label: {
                Text(cancelled ? "Manage Subscription" : "Manage or Cancel Subscription")
                    .font(CX.heading(16)).foregroundStyle(CX.navy)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(CX.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
            }.buttonStyle(PressStyle())
            if !cancelled {
                Text("Cancelling stops the next renewal - you keep Pro until the current period ends.")
                    .font(CX.label(11)).foregroundStyle(CX.navySoft).multilineTextAlignment(.center)
            }
        }
    }

    /// " until 27 Jun" when we know the expiry, else "" (Pro keeps until the period ends).
    private var expiryClause: String {
        guard let exp = store.proExpiration else { return " until the current period ends" }
        return " until \(exp.formatted(date: .abbreviated, time: .omitted))"
    }

    /// Open Apple's native Manage Subscriptions sheet (the only sanctioned way to
    /// cancel an auto-renewing subscription — it can't be cancelled in-app).
    private func manageSubscriptions() {
        guard let scene = UIApplication.shared.connectedScenes
            .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene else {
            // Fall back to the App Store subscriptions page.
            if let url = URL(string: "https://apps.apple.com/account/subscriptions") {
                UIApplication.shared.open(url)
            }
            return
        }
        Task {
            try? await AppStore.showManageSubscriptions(in: scene)
            await store.refreshEntitlement()   // reflect a just-made cancellation
        }
    }

    // MARK: Free vs Pro comparison

    /// One cell in the comparison: a tick, a cross, or a short value (energy).
    private enum CompareCell { case yes, no, value(String) }

    private var comparisonCard: some View {
        CXCard {
            VStack(spacing: 0) {
                // Column headers.
                HStack(spacing: 0) {
                    Text("What you get").font(CX.label(12)).foregroundStyle(CX.navySoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("FREE").font(CX.label(12)).foregroundStyle(CX.navySoft).frame(width: 72)
                    Text("PRO").font(CX.label(12)).foregroundStyle(CX.orange).frame(width: 72)
                }
                .padding(.bottom, 4)
                compareRow("Simulator cases", free: .value("1"), pro: .value("All"))
                compareRow("Credits every month", free: .no, pro: .value("1,000"))
                compareRow("Clinical insights & AI tutor", free: .no, pro: .yes)
                compareRow("Advanced & senior-level cases", free: .no, pro: .yes)
                compareRow("Full mentor reasoning", free: .no, pro: .yes)
            }.frame(maxWidth: .infinity)
        }
    }

    private func compareRow(_ title: String, free: CompareCell, pro: CompareCell) -> some View {
        VStack(spacing: 0) {
            Divider().overlay(CX.hairline)
            HStack(spacing: 0) {
                Text(title).font(CX.body(14)).foregroundStyle(CX.navy)
                    .frame(maxWidth: .infinity, alignment: .leading)
                compareCell(free, valueTint: CX.navySoft).frame(width: 72)
                compareCell(pro, valueTint: CX.teal).frame(width: 72)
            }
            .padding(.vertical, 11)
        }
    }

    @ViewBuilder private func compareCell(_ c: CompareCell, valueTint: Color) -> some View {
        switch c {
        case .yes:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 19)).foregroundStyle(CX.teal)
        case .no:
            Image(systemName: "xmark.circle.fill").font(.system(size: 19)).foregroundStyle(CX.navySoft.opacity(0.3))
        case .value(let s):
            Text(s).font(CX.heading(15)).foregroundStyle(valueTint)
                .lineLimit(1).minimumScaleFactor(0.6).allowsTightening(true)
                .multilineTextAlignment(.center)
        }
    }

    // MARK: Actions

    private func subscribe() async {
        guard let id = selectedID, let plan = store.plans.first(where: { $0.id == id }) else { return }
        working = true; message = nil
        defer { working = false }
        do {
            switch try await store.purchase(plan) {
            case .success: dismiss()
            case .pending:  message = "Your purchase is pending approval."
            case .cancelled: break
            }
        } catch {
            message = "Purchase couldn't be completed. Please try again."
        }
    }

    private func restore() async {
        working = true; message = nil
        await store.restore()
        working = false
        if store.isPro { dismiss() } else { message = "No active subscription found to restore." }
    }
}
