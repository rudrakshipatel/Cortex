import SwiftUI

/// Cortex onboarding — a short two-step flow: sign in (or continue as a guest),
/// then set a daily pace + reminders. The Pro paywall is no longer part of
/// onboarding; it's shown once right after the user solves their first case.
struct OnboardingFlow: View {
    @EnvironmentObject var app: AppState
    @State private var step: Step
    @State private var forward = true

    enum Step {
        case auth, setup

        var name: String {
            switch self {
            case .auth: "Auth"; case .setup: "Setup"
            }
        }
    }

    init(startAt: Step = .auth) { _step = State(initialValue: startAt) }

    var body: some View {
        screen
            .transition(.asymmetric(
                insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                removal:   .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
            .animation(.easeOut(duration: 0.38), value: step)
            // Analytics: one screen per onboarding step.
            .onAppear { Analytics.screen("Onboarding · \(step.name)") }
            .onChange(of: step) { _, s in Analytics.screen("Onboarding · \(s.name)") }
    }

    @ViewBuilder private var screen: some View {
        switch step {
        case .auth:
            AppBackground {
                AuthScreen(isSignIn: false, onDone: { go(.setup) })
            }
        case .setup:
            AppBackground { SetupScreen(onNext: finish) }
        }
    }

    private func go(_ s: Step)   { forward = true;  step = s }
    private func finish()        { withAnimation { app.finishOnboarding() } }
}

// MARK: - Shared chrome

/// Top bar with an optional back button and an animated progress track.
private struct OnbBar: View {
    var progress: Double
    var onBack: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            if let onBack {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(CX.ink)
                        .frame(width: 38, height: 38)
                        .background(CX.card, in: Circle())
                        .overlay(Circle().stroke(CX.ink, lineWidth: 1.5))
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(CX.navy.opacity(0.10))
                    Capsule().fill(CX.ink)
                        .frame(width: max(12, geo.size.width * progress))
                }
            }
            .frame(height: 10)
            .animation(.easeOut(duration: 0.45), value: progress)
        }
        .padding(.horizontal, 20).padding(.top, 12)
    }
}

/// A selectable option row used across the personalization screens.
private struct OptionRow: View {
    var icon: String? = nil
    var title: String
    var subtitle: String? = nil
    var selected: Bool
    var onTap: () -> Void

    var body: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            onTap()
        } label: {
            HStack(spacing: 13) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 22))
                        .foregroundStyle(selected ? CX.orange : CX.teal)
                        .frame(width: 26)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(CX.heading(17)).foregroundStyle(CX.navy)
                        .multilineTextAlignment(.leading)
                    if let subtitle {
                        Text(subtitle).font(CX.body(13)).foregroundStyle(CX.navySoft)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(selected ? CX.mustard : CX.hairline)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color(hex: 0xFAEBCF) : CX.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(selected ? CX.ink : CX.hairline, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

private struct ScreenTitle: View {
    var title: String
    var subtitle: String
    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(CX.title(27)).foregroundStyle(CX.navy)
            Text(subtitle).font(CX.body(15)).foregroundStyle(CX.navySoft)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 6)
    }
}

/// A rounded message bubble with a small tail on the leading edge — used to make
/// Dr. Vix look like he's speaking.
struct SpeechBubble<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CX.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
            .overlay(alignment: .leading) {
                BubbleTail()
                    .fill(CX.card)
                    .overlay(BubbleTail().stroke(CX.hairline, lineWidth: 1.5))
                    .frame(width: 9, height: 16)
                    .offset(x: -8)
            }
    }
}

private struct BubbleTail: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.midY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// A delayed scale + fade "pop in" used by the walkthrough reveals.
private struct PopIn: ViewModifier {
    var delay: Double = 0
    var fromScale: CGFloat = 0.6
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(shown ? 1 : fromScale)
            .opacity(shown ? 1 : 0)
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.62)) { shown = true }
                }
            }
    }
}

private extension View {
    func popIn(delay: Double = 0, fromScale: CGFloat = 0.6) -> some View {
        modifier(PopIn(delay: delay, fromScale: fromScale))
    }
}

// MARK: - 3. Auth

private struct AuthScreen: View {
    var isSignIn = false
    var onBack: (() -> Void)? = nil
    var onDone: () -> Void

    @EnvironmentObject var app: AppState
    @EnvironmentObject var sb: SupabaseService
    @State private var working: String?     // which provider is in-flight
    @State private var error: String?
    @State private var showEmail = false

    var body: some View {
        VStack(spacing: 0) {
            if let onBack {
                HStack {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(CX.navySoft)
                            .frame(width: 38, height: 38)
                            .background(CX.card, in: Circle())
                            .overlay(Circle().stroke(CX.hairline, lineWidth: 1))
                    }
                    Spacer()
                }
            }
            Spacer()
            CortexLogo(layout: .stacked, size: 68, showTagline: true)
            Spacer().frame(height: 12)
            Text(isSignIn ? "Welcome back" : "Save your progress")
                .font(CX.title(26)).foregroundStyle(CX.navy)
            Spacer().frame(height: 4)
            Text(isSignIn
                 ? "Sign in to pick up your score and roadmap right where you left off."
                 : "Sign in to save your score and roadmap and keep them on every device.")
                .font(CX.body(14)).foregroundStyle(CX.navySoft)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            Spacer().frame(height: 12)
            VixClip(anim: .wave, size: 150, fallback: .idle)
            Spacer()

            VStack(spacing: 13) {
                authButton("Continue with Google", system: "g.circle.fill",
                           fg: .white, bg: AnyShapeStyle(CX.navy), provider: "google")
                authButton("Continue with Apple", system: "applelogo",
                           fg: .white, bg: AnyShapeStyle(Color.black), provider: "apple")

                Button { showEmail = true } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "envelope.fill")
                        Text("Continue with Email")
                    }
                    .font(CX.heading(17)).foregroundStyle(CX.navy)
                    .frame(maxWidth: .infinity).padding(.vertical, 17)
                    .background(CX.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
                }
                .buttonStyle(PressStyle())
                .disabled(working != nil)

                if let error {
                    Text(error).font(CX.label(13)).foregroundStyle(CX.orange)
                        .multilineTextAlignment(.center)
                }

                Text("By continuing, you agree to our terms & privacy policy.")
                    .font(CX.label(11)).foregroundStyle(CX.navySoft)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 24).padding(.vertical, 22)
        .sheet(isPresented: $showEmail) {
            // The sheet binds the account itself; a signed-in state means success.
            EmailSignInSheet(onSignedIn: onDone)
        }
    }

    private func authButton(_ title: String, system: String, fg: Color, bg: AnyShapeStyle, provider: String) -> some View {
        Button { signIn(provider) } label: {
            HStack(spacing: 8) {
                if working == provider { ProgressView().tint(fg) }
                else { Image(systemName: system) }
                Text(title)
            }
            .font(CX.heading(17)).foregroundStyle(fg)
            .frame(maxWidth: .infinity).padding(.vertical, 17)
            .background(bg)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .disabled(working != nil)
    }

    private func signIn(_ provider: String) {
        error = nil; working = provider
        Task {
            do {
                _ = try await sb.signInWithOAuth(provider: provider)
                // Load this account's cloud profile (creates a fresh one for a new
                // account), then hand back to the flow — it decides between the Pro
                // paywall and launch.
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

// MARK: - 3b. Email sign-in (6-digit code)

struct EmailSignInSheet: View {
    /// Called after a verified code has bound the account. Onboarding uses this
    /// to advance the flow; callers elsewhere can ignore it.
    var onSignedIn: (() -> Void)? = nil

    @EnvironmentObject var app: AppState
    @EnvironmentObject var sb: SupabaseService
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    enum Stage { case email, code }
    @State private var stage: Stage = .email
    @State private var email = ""
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?

    private var emailValid: Bool {
        let e = email.trimmingCharacters(in: .whitespaces)
        return e.contains("@") && e.contains(".") && e.count >= 5
    }

    var body: some View {
        AppBackground {
            VStack(spacing: 20) {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 26)).foregroundStyle(CX.navySoft)
                    }
                }
                Spacer()
                Image(systemName: stage == .email ? "envelope.fill" : "lock.shield.fill")
                    .font(.system(size: 52)).foregroundStyle(CX.teal)

                if stage == .email {
                    Text("Sign in with Email").font(CX.title(24)).foregroundStyle(CX.navy)
                    Text("We'll email you a 6-digit code.")
                        .font(CX.body(15)).foregroundStyle(CX.navySoft).multilineTextAlignment(.center)
                    TextField("you@example.com", text: $email)
                        .keyboardType(.emailAddress).textContentType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focused)
                        .font(CX.body(17)).foregroundStyle(CX.navy).tint(CX.navy).padding(16)
                        .background(CX.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(CX.hairline, lineWidth: 1.5))
                    primaryButton("Send Code", enabled: emailValid) { Task { await send() } }
                } else {
                    Text("Enter the code").font(CX.title(24)).foregroundStyle(CX.navy)
                    Text("Sent to \(email)")
                        .font(CX.body(15)).foregroundStyle(CX.navySoft).multilineTextAlignment(.center)
                    TextField("123456", text: $code)
                        .keyboardType(.numberPad).textContentType(.oneTimeCode)
                        .focused($focused)
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(CX.navy).tint(CX.navy)
                        .multilineTextAlignment(.center).kerning(8)
                        .padding(16)
                        .background(CX.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(CX.hairline, lineWidth: 1.5))
                        .onChange(of: code) { _, v in
                            code = String(v.filter(\.isNumber).prefix(6))
                            if code.count == 6 { Task { await verify() } }
                        }
                    primaryButton("Verify", enabled: code.count == 6) { Task { await verify() } }
                    Button("Use a different email") { stage = .email; code = ""; error = nil }
                        .font(CX.label(14)).foregroundStyle(CX.teal)
                }

                if let error {
                    Text(error).font(CX.label(13)).foregroundStyle(CX.orange).multilineTextAlignment(.center)
                }
                Spacer()
            }
            .padding(.horizontal, 24).padding(.vertical, 18)
        }
        .onAppear { focused = true }
    }

    private func primaryButton(_ title: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                if busy { ProgressView().tint(.white) } else { Text(title) }
            }
            .font(CX.heading(17)).foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            .background(enabled ? AnyShapeStyle(CX.orangeButton) : AnyShapeStyle(CX.navySoft.opacity(0.4)),
                       in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .disabled(!enabled || busy)
    }

    private func send() async {
        error = nil; busy = true; defer { busy = false }
        do {
            try await sb.sendEmailCode(email.trimmingCharacters(in: .whitespaces).lowercased())
            stage = .code; code = ""; focused = true
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "Couldn't send the code."
        }
    }

    private func verify() async {
        guard !busy else { return }
        error = nil; busy = true; defer { busy = false }
        do {
            _ = try await sb.verifyEmailCode(email.trimmingCharacters(in: .whitespaces).lowercased(), code: code)
            await app.bindAccount()
            dismiss()
            onSignedIn?()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? "That code didn't work."
            code = ""
        }
    }
}

// MARK: - Setup (notifications + daily commitment, merged)

/// The single second onboarding slide: pick a daily pace and a reminder time.
/// Continuing schedules the daily reminder (which also triggers the system
/// notification-permission prompt) or turns reminders off — folding the old
/// "allow notifications" step into the commitment picker.
private struct SetupScreen: View {
    var onNext: () -> Void
    @EnvironmentObject var app: AppState
    @State private var goal = 5
    @State private var hour: Int? = 9

    private let goals: [(Int, String)] = [(3, "Casual"), (5, "Regular"), (10, "Serious")]
    private let times: [(Int, String, String)] = [
        (9, "Morning", "sun.max.fill"), (12, "Lunch", "cloud.sun.fill"), (18, "Evening", "moon.fill"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            OnbBar(progress: 1.0)
            Spacer().frame(height: 16)
            ScreenTitle(title: "Set your daily commitment",
                        subtitle: "Pick a pace you'll keep, and when we'll remind you. Turn on notifications so your patient can nudge you.")
            Spacer().frame(height: 12)
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Patients a day").font(CX.heading(15)).foregroundStyle(CX.navySoft)
                    Spacer().frame(height: 10)
                    HStack(spacing: 10) {
                        ForEach(goals, id: \.0) { g in goalCard(g.0, g.1) }
                    }
                    Spacer().frame(height: 20)
                    Text("When should we bring your patient?").font(CX.heading(15)).foregroundStyle(CX.navySoft)
                    Spacer().frame(height: 10)
                    HStack(spacing: 10) {
                        ForEach(times, id: \.0) { t in timeCard(t.0, t.1, t.2) }
                    }
                    Spacer().frame(height: 10)
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        hour = nil
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: hour == nil ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(hour == nil ? CX.orange : CX.hairline)
                            Text("No reminders for now").font(CX.body(14)).foregroundStyle(CX.navySoft)
                        }
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20).padding(.vertical, 6)
            }
            CXButton(title: "Start learning") {
                app.dailyGoalCases = goal
                if let hour {
                    NotificationManager.shared.scheduleDailyReminder(hour: hour, minute: 0)
                } else {
                    NotificationManager.shared.cancelDailyReminder()
                }
                onNext()
            }
            .padding(.horizontal, 20).padding(.top, 8)
        }
        .padding(.bottom, 20)
    }

    private func goalCard(_ value: Int, _ label: String) -> some View {
        let on = goal == value
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            goal = value
        } label: {
            VStack(spacing: 4) {
                Text("\(value)")
                    .font(CX.serif(28))
                    .foregroundStyle(on ? CX.cream : CX.navy)
                Text(label).font(CX.label(12))
                    .foregroundStyle(on ? .white.opacity(0.9) : CX.navySoft)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16)
            .background {
                if on { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(CX.ink) }
                else { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(CX.card) }
            }
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(on ? .clear : CX.hairline, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }

    private func timeCard(_ h: Int, _ label: String, _ icon: String) -> some View {
        let on = hour == h
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            hour = h
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 22))
                    .foregroundStyle(on ? CX.ink : CX.navySoft)
                    .symbolEffect(.bounce, value: on)
                Text(label).font(CX.label(12)).foregroundStyle(CX.navy)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 15)
            .background(on ? CX.mustard : CX.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(on ? CX.mustard : CX.hairline, lineWidth: 1.5))
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: on)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 14. Pro paywall (after sign-in, before launch)

/// The Pro paywall shown once right after the user solves their first case: a
/// Free-vs-Pro comparison (tick / cross), what Pro unlocks, then the two Pro
/// plans. "Maybe later" dismisses and stays on the free plan.
struct ProPaywallScreen: View {
    var onDone: () -> Void
    @EnvironmentObject var store: StoreManager
    @State private var selectedId: String?
    @State private var working = false
    @State private var message: String?

    /// Free-vs-Pro feature matrix. (Free gets 1 simulator case and unlimited
    /// MCQs; the rest is what Pro adds.)
    private let rows: [(String, Bool, Bool)] = [
        ("Unlimited clinical MCQs", true, true),
        ("Full simulator access", false, true),
        ("1,000 Credits every month", false, true),
        ("Core clinical insights & rationale", false, true),
        ("AI tutor — Ask Dr. Vix", false, true),
        ("Advanced & senior-level cases", false, true),
    ]

    private var selected: ProPlan? { store.plans.first { $0.id == selectedId } }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    VixClip(anim: .wave, size: 110, fallback: .hero).padding(.top, 14)
                    Text("Unlock Curion Pro").font(CX.title(30)).foregroundStyle(CX.navy)
                    Text("See exactly what Pro adds — then pick a plan.")
                        .font(CX.heading(16)).foregroundStyle(CX.navySoft)
                        .multilineTextAlignment(.center)
                    comparison
                    planPicker
                    if let message {
                        Text(message).font(CX.label(13)).foregroundStyle(CX.orange)
                            .multilineTextAlignment(.center)
                    }
                    Text("Auto-renewable subscription. Cancel anytime in Settings ▸ Apple ID ▸ Subscriptions.")
                        .font(CX.label(11)).foregroundStyle(CX.navySoft)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 20).padding(.bottom, 10)
            }
            VStack(spacing: 8) {
                CXButton(title: working ? "Processing…" : cta, icon: nil, style: .teal,
                         enabled: !working && !store.plans.isEmpty) {
                    Task { await subscribe() }
                }
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onDone()
                } label: {
                    Text("Maybe later").font(CX.label(15)).foregroundStyle(CX.navySoft)
                }
            }
            .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 14)
        }
        .onAppear { selectedId = selectedId ?? defaultPlanId }
        .onChange(of: store.plans.count) { _, _ in selectedId = selectedId ?? defaultPlanId }
    }

    private var cta: String { selected?.trialLabel != nil ? "Start Free Trial" : "Go Pro" }

    private var defaultPlanId: String? {
        store.plans.first(where: \.isAnnual)?.id ?? store.plans.first?.id
    }

    private var comparison: some View {
        CXCard {
            VStack(spacing: 0) {
                HStack {
                    Text("What you get").font(CX.heading(14)).foregroundStyle(CX.navySoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("Free").font(CX.label(13)).foregroundStyle(CX.navySoft).frame(width: 52)
                    Text("Pro").font(CX.label(13)).foregroundStyle(CX.orange).frame(width: 52)
                }
                .padding(.bottom, 10)
                ForEach(rows, id: \.0) { r in
                    Rectangle().fill(CX.hairline).frame(height: 1)
                    HStack {
                        Text(r.0).font(CX.body(14)).foregroundStyle(CX.navy)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        mark(r.1).frame(width: 52)
                        mark(r.2).frame(width: 52)
                    }
                    .padding(.vertical, 11)
                }
            }
        }
    }

    private func mark(_ on: Bool) -> some View {
        Image(systemName: on ? "checkmark.circle.fill" : "xmark.circle.fill")
            .font(.system(size: 20))
            .foregroundStyle(on ? CX.teal : .red.opacity(0.5))
    }

    @ViewBuilder private var planPicker: some View {
        if store.plans.isEmpty {
            CXCard {
                VStack(spacing: 8) {
                    if store.loadFailed {
                        Text("Plans are unavailable right now.")
                            .font(CX.body(15)).foregroundStyle(CX.navy)
                            .multilineTextAlignment(.center)
                    } else {
                        ProgressView().tint(CX.teal)
                        Text("Loading plans…").font(CX.label(13)).foregroundStyle(CX.navySoft)
                    }
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
        } else {
            VStack(spacing: 10) {
                ForEach(store.plans) { p in planRow(p, p.id == selectedId) }
            }
        }
    }

    private func planRow(_ plan: ProPlan, _ isSelected: Bool) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            selectedId = plan.id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(isSelected ? CX.mustard : CX.hairline)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(plan.title).font(CX.heading(17)).foregroundStyle(isSelected ? CX.cream : CX.navy).lineLimit(1)
                        if plan.isAnnual {
                            Text("BEST VALUE")
                                .font(.system(size: 10, weight: .bold)).kerning(0.6)
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(CX.tomato, in: Capsule())
                        }
                    }
                    Text(plan.periodLabel).font(CX.body(14)).foregroundStyle(isSelected ? CX.cream.opacity(0.75) : CX.navySoft)
                    if let trial = plan.trialLabel {
                        Text("✨ \(trial), then renews").font(CX.label(12)).foregroundStyle(isSelected ? CX.mustard : CX.teal)
                    }
                }
                Spacer(minLength: 8)
                Text(plan.priceString).font(CX.serif(20)).foregroundStyle(isSelected ? CX.cream : CX.navy)
            }
            .padding(16)
            .background(isSelected ? CX.ink : CX.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isSelected ? .clear : CX.hairline, lineWidth: 1.5))
            .scaleEffect(isSelected ? 1 : 0.985)
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: isSelected)
        }
        .buttonStyle(.plain)
    }

    private func subscribe() async {
        guard let plan = selected else { return }
        working = true; message = nil
        defer { working = false }
        do {
            let outcome = try await store.purchase(plan)
            switch outcome {
            case .success: onDone()
            case .pending: message = "Your purchase is pending approval."
            default: break
            }
        } catch {
            message = "Purchase couldn't be completed. Please try again."
        }
    }
}

