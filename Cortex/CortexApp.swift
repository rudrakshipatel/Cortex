import SwiftUI
import UIKit
import UserNotifications

@main
struct CortexApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var app = AppState()
    @StateObject private var store = ContentStore()
    @StateObject private var notif = NotificationManager.shared
    @StateObject private var storeManager = StoreManager()
    @Environment(\.scenePhase) private var scenePhase
    /// Me tab ▸ Dark mode. Light is the default; dark uses the aubergine palette.
    @AppStorage("darkMode") private var darkMode = false

    init() {
        CXFonts.register()   // bundled Instrument Serif display face
        // Boot PostHog analytics (no-op until a real phc_… key is set).
        Analytics.start()
        // Shared code (backend / profile sync) reports events + non-fatal errors here.
        Telemetry.sink = { Analytics.capture($0, $1) }
        // Haptics / sounds (Me ▸ Feedback). Only the player app turns this on.
        Feedback.isEnabled = true
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                // "STAGING" / "NO BACKEND" capsule in non-production builds (never in production).
                .environmentBadge()
                .environmentObject(app)
                .environmentObject(store)
                .environmentObject(notif)
                .environmentObject(storeManager)
                .environmentObject(SupabaseService.shared)
                .tint(CX.ink)
                .preferredColorScheme(darkMode ? .dark : .light)
                // Widgets follow Curion's own Light/Dark setting, not the iPhone's.
                .onAppear { WidgetSync.updateAppearance(dark: darkMode) }
                .onChange(of: darkMode) { _, dark in WidgetSync.updateAppearance(dark: dark) }
                // Refill Energy (and roll the league) whenever the app comes to the
                // foreground, so a new GMT day restores energy even if the app was
                // left open or backgrounded across midnight.
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        app.refreshForNewDay()
                        // A profile load that failed earlier retries now, not at its next backoff.
                        app.retryBindIfNeeded()
                        Task { await RateUsCenter.shared.refresh() }
                    } else {
                        // Persist this account's progress when leaving the foreground.
                        Task { await app.pushProfileNow() }
                    }
                }
                // A friend's challenge link. Universal Links arrive as a browsing
                // user activity when the app is already running, and as a plain
                // URL open on a cold launch — handle both.
                .onOpenURL { url in
                    // Home Screen / Lock Screen widget taps (curion://…).
                    if let route = WidgetRoute(url: url) {
                        WidgetRouter.debugLog("open url \(url.absoluteString) → \(route)")
                        WidgetRouter.shared.pending = route; return
                    }
                    if let link = CortexLink.parse(url) { app.pendingLink = link }
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL, let link = CortexLink.parse(url) {
                        app.pendingLink = link
                    }
                }
                // Mirror the real StoreKit subscription entitlement into AppState.
                .onChange(of: storeManager.isPro) { _, pro in app.isPro = pro }
                // Admin "Rate us" arriving as a silent push while the app is open.
                .onReceive(NotificationCenter.default.publisher(for: .curionRateUs)) { n in
                    if let id = n.userInfo?["id"] as? String { RateUsCenter.shared.offer(id) }
                }
                .task(id: storeManager.isPro) { app.isPro = storeManager.isPro }
                .task {
                    // Register for remote push and pull any content published to all users.
                    UIApplication.shared.registerForRemoteNotifications()
                    // Top up the rotating daily reminders (45 days ahead).
                    await NotificationManager.shared.refreshReminderIfOn()
                    // Cold launch with a restored session → load the account's profile.
                    if SupabaseService.shared.isSignedIn { await app.bindAccount() }
                    await SupabaseService.shared.syncContent(into: store)
                    if FeatureFlags.mcqEnabled { await SupabaseService.shared.syncMCQs(into: store) }
                    await SupabaseService.shared.submitScore(
                        playerId: app.leaderboardId, username: app.displayName, xp: app.lifetimeXP)
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var sb: SupabaseService
    @EnvironmentObject var storeManager: StoreManager
    /// Becomes true once the launch motion graphic has played in full. Until
    /// then the launch screen stays up even if the account has already loaded.
    @State private var introDone = false
    /// Changes whenever the signed-in identity or its contact details change.
    private var contactKey: String { "\(sb.userId ?? "")|\(sb.userEmail ?? "")|\(sb.accountDisplayName ?? "")" }
    var body: some View {
        Group {
            if let key = ProcessInfo.processInfo.environment["CX_SCREEN"], !key.isEmpty {
                DebugRouter(key: key)                 // verification-only, off in production
            } else if !app.onboarded {
                // ONE onboarding branch for the whole first run. A signed-in but
                // unfinished account starts at Dr. Vix's welcome (and skips the
                // save step); everyone else starts at the hook. `startAt` is only read at first init, so
                // flipping it mid-flow is harmless.
                OnboardingFlow(startAt: sb.isSignedIn ? .welcome : .hook)
            } else if app.isSyncing || !introDone {
                // Launch screen: plays the whole Curion motion graphic, and stays
                // longer only if the account's profile is still loading.
                SyncingScreen()
            } else {
                MainTabView()
            }
        }
        .transition(.opacity)
        .animation(.easeInOut, value: sb.isSignedIn)
        .animation(.easeInOut, value: app.isSyncing)
        .animation(.easeInOut, value: app.onboarded)
        .animation(.easeInOut(duration: 0.45), value: introDone)
        .task {
            try? await Task.sleep(for: .seconds(SyncingScreen.introDuration))
            introDone = true
        }
        // Keep the RevenueCat identity == the Supabase user. Runs on cold launch
        // (userId is restored from UserDefaults) and on every sign-in/out.
        // Also re-runs when the email/name arrive, so both dashboards always carry
        // the account's contact details: RevenueCat ($email / $displayName) and
        // PostHog (person properties `email` / `name`).
        .task(id: contactKey) {
            await storeManager.identify(sb.userId)
            guard let uid = sb.userId, !uid.isEmpty else { return }
            let email = sb.userEmail, name = sb.accountDisplayName
            Analytics.identify(uid, ["email": email ?? "", "name": name ?? ""])
            await storeManager.setContact(email: email, name: name)
        }
        // PostHog: reset only on a real sign-out (signed-in → signed-out).
        // Resetting whenever the user is merely signed out (e.g. every cold
        // launch before sign-in) threw away the anonymous id and split one
        // player into many people.
        .onChange(of: sb.userId) { old, new in
            if (new ?? "").isEmpty, let prev = old, !prev.isEmpty { Analytics.reset() }
            // Signed out / deleted: nothing personal stays on the widgets.
            if (new ?? "").isEmpty { WidgetSync.clear() }
        }
    }
}

/// The app's launch / loading screen — shown every time Curion opens while the
/// account's progress loads. Purely the wordmark motion graphic, centred.
///
/// Motion: the ink stem of the "i" rises, its mustard dot drops in and squashes
/// on landing, ripples ring out, and "Cur" / "on" slide out from the "i" to
/// assemble the wordmark.
struct SyncingScreen: View {
    /// How long the full launch motion takes to play out, plus a short beat to
    /// enjoy the finished wordmark.
    static let introDuration: Double = 2.5
    @State private var stem = false          // the ı stem rises
    @State private var dotDrop = false       // dot falls into place
    @State private var squash = false        // landing squash
    @State private var ripple = false        // concentric rings
    @State private var spread = false        // "Cur" + "on" slide outward

    private let wordSize: CGFloat = 72

    var body: some View {
        AppBackground {
            assemblingWordmark
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear(perform: runIntro)
    }

    private func runIntro() {
        withAnimation(.easeOut(duration: 0.35).delay(0.1)) { stem = true }
        withAnimation(.easeIn(duration: 0.32).delay(0.4)) { dotDrop = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.72) {
            withAnimation(.easeOut(duration: 0.08)) { squash = true }
            withAnimation(.easeOut(duration: 1.1)) { ripple = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.45)) { squash = false }
            }
        }
        withAnimation(.spring(response: 0.6, dampingFraction: 0.82).delay(0.95)) { spread = true }
    }

    // MARK: Wordmark — "cur" ı "on", assembled outward from the i
    private var assemblingWordmark: some View {
        // Same face as the in-app wordmark (OnbWordmark): lowercase "curion", bold serif.
        let font = CX.serif(wordSize, .bold)
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("cur")
                .opacity(spread ? 1 : 0)
                .offset(x: spread ? 0 : wordSize * 0.65)
                .blur(radius: spread ? 0 : 4)
            Text("\u{0131}")
                .scaleEffect(x: 1, y: stem ? 1 : 0.01, anchor: .bottom)
                .overlay(alignment: .top) { dotAndRipples }
            Text("on")
                .opacity(spread ? 1 : 0)
                .offset(x: spread ? 0 : -wordSize * 0.58)
                .blur(radius: spread ? 0 : 4)
        }
        .font(font)
        .kerning(-wordSize * 0.02)
        .foregroundStyle(CX.ink)
    }

    private var dotAndRipples: some View {
        let d = wordSize * 0.2
        return ZStack {
            ForEach(0..<2, id: \.self) { i in
                Circle().stroke(CX.mustard.opacity(ripple ? 0 : 0.7), lineWidth: 1.5)
                    .frame(width: d, height: d)
                    .scaleEffect(ripple ? CGFloat(9 + i * 6) : 1)
                    .animation(.easeOut(duration: 1.1).delay(Double(i) * 0.18), value: ripple)
            }
            Circle().fill(CX.mustard)
                .frame(width: d, height: d)
                .scaleEffect(x: squash ? 1.45 : 1, y: squash ? 0.6 : 1, anchor: .bottom)
        }
        .offset(y: wordSize * 0.085 + (dotDrop ? 0 : -320))
        .opacity(dotDrop ? 1 : 0)
    }
}

/// Renders a single screen selected by the CX_SCREEN launch env var so each
/// screen can be screenshotted without UI automation. Inert unless the var is set.
struct DebugRouter: View {
    let key: String
    var body: some View {
        switch key {
        case "auth":          OnboardingFlow(startAt: .save)
        case "reminder":      OnboardingFlow(startAt: .reminder)
        case "intro":         OnboardingFlow(startAt: .hook)
        case "paywall":       CurionPaywall(onClose: {})
        case "amc_onb":       OnboardingFlow(startAt: .amcMode)
        case "amc_tab":       AMCSimulatorView(amc: AMCStore())
        case "amc_reading":   AMCStationView(session: AMCDemo.session(phase: .reading), onClose: {})
        case "amc_task":      AMCStationView(session: AMCDemo.session(phase: .task), onClose: {})
        case "amc_result":    AMCResultView(result: AMCDemo.result, onDone: {})
        case "amc_marking":   AMCMarkingView(station: AMCDemo.markingStation, lines: AMCDemo.markingLines).background(CX.bgTop.ignoresSafeArea())
        case "amc_settings":  ExamModeSheet()
        case "amc_detail":    NavigationStack { AMCStationDetail(station: AMCDemo.station, amc: AMCStore()) }
        case "amc_insights":  NavigationStack { AMCInsightsView() }
        case "case_info":     CaseFlow(clinicalCase: Seed.rlsCase)
        case "case_tests":    CaseFlow(clinicalCase: Seed.rlsCase, initialStep: .tests)
        case "case_results":  CaseFlow(clinicalCase: Seed.rlsCase, initialStep: .results)
        case "case_dx":       CaseFlow(clinicalCase: Seed.rlsCase, initialStep: .diagnosis)
        case "case_tx":       CaseFlow(clinicalCase: Seed.rlsCase, initialStep: .treatment)
        case "case_outcome":  CaseFlow(clinicalCase: Seed.rlsCase, initialStep: .outcome)
        case "practice":      PracticeView()
        case "leagues":       LeaguesView()
        case "me":            MeView()
        #if DEBUG
        case let k where k.hasPrefix("onb_"):
            // onb_<step> (blank answers) or onb_<step>_demo (design-board answers).
            let parts = k.dropFirst(4).split(separator: "_")
            OnboardingFlow(startAt: OnboardingFlow.Step(rawValue: String(parts.first ?? "hook")) ?? .hook,
                           demo: parts.contains("demo") || parts.contains("exposure") || parts.contains { OnbGoal(rawValue: String($0)) != nil },
                           demoExposure: parts.contains("exposure"),
                           demoGoal: parts.dropFirst().compactMap { OnbGoal(rawValue: String($0)) }.first)
        case "insights_demo": NavigationStack { InsightsView(demo: .demo) }
        case "end_home":       CoachCompletionPreview()
        case "end_sim":        SimWalkthroughCompletionPreview()
        case "credits_sheet":  MainTabView().sheet(isPresented: .constant(true)) { CreditsSheet() }
        case "demo_encounter": SimEncounterView(store: MarketingDemo.store())
        case "demo_chart":     SimEncounterView(store: MarketingDemo.store(), demoSheet: "chart")
        case "demo_act":       SimEncounterView(store: MarketingDemo.store(), demoSheet: "act")
        case "demo_monitor":   SimEncounterView(store: MarketingDemo.store(), demoSheet: "monitor")
        case "demo_drvix":     SimEncounterView(store: MarketingDemo.store(), demoSheet: "drvix")
        case "demo_debrief":   SimEncounterView(store: MarketingDemo.store(debriefReady: true))
        case "demo_live":      MarketingDemoLive()
        case "signin_me":      AppBackground { OnbSignInScreen(onDone: {}, showStartHere: false) }
        case "email_signin":   EmailSignInSheet()
        case "signin_case":    AppBackground { OnbSignInScreen(onDone: {}, showStartHere: false, title: "Sign in to see your *score*.", subtitle: "Cases are graded securely on our server. Sign in to get your result, and keep your plan, scores and notes saved.") }
        case "email_code":     EmailSignInSheet(debugCodeStage: true)
        case "demo_debrief_live": MarketingDemoDebrief()
        case "demo_debrief_loading": SimEncounterView(store: { let s = MarketingDemo.store(); s.phase = .debrief; return s }())
        #endif
        case "pro":           GoProSheet()
        case "rate_us":       RateUsDemo()
        case "rate_us_thanks": WardApplauseView(onClose: { _ in }, startThanked: true)
        case "launch", "loading", "syncing": SyncingScreen()
        default:              MainTabView()
        }
    }
}

/// CX_SCREEN=rate_us: try the rate-us screen over and over (debug/demo only).
private struct RateUsDemo: View {
    @State private var run = 0
    @State private var closedVia: String?
    var body: some View {
        if let closedVia {
            AppBackground {
                VStack(spacing: 14) {
                    Text("Rate-us screen closed").font(CX.serif(24, .bold)).foregroundStyle(CX.ink)
                    Text("via \(closedVia)").foregroundStyle(CX.muted)
                    Button("Show it again") { self.closedVia = nil; run += 1 }
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(CX.onCta)
                        .padding(.horizontal, 28).padding(.vertical, 14)
                        .background(Capsule().fill(CX.cta))
                }
            }
        } else {
            WardApplauseView(onClose: { done in closedVia = done ? "Back to my patients" : "Maybe later" })
                .id(run)
        }
    }
}
