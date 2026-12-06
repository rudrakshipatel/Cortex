import SwiftUI

/// Curion onboarding — the goal-oriented flow (screens live in
/// OnboardingScreens.swift). Hook → Dr. Vix welcome → questions (country, stage,
/// confidence, goal, exam, specialties, pace, reminder) → plan ready → save the
/// plan with an account → the Curion Pro paywall (7-day free trial). Signed-in
/// users start at the welcome and skip the save step; Pro users skip the paywall.
struct OnboardingFlow: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var sb: SupabaseService
    @EnvironmentObject var storeManager: StoreManager
    @StateObject private var answers: OnbAnswers
    @State private var step: Step
    @State private var history: [Step] = []
    @State private var forward = true
    @State private var showSignIn = false

    enum Step: String, CaseIterable {
        case hook, welcome, country, stage, level, goal, exam, start, payoff, why, specialties, daily, reminder, plan, save, pro
        var name: String { rawValue.capitalized }
    }

    init(startAt: Step = .hook, demo: Bool = false, demoExposure: Bool = false, demoGoal: OnbGoal? = nil) {
        _step = State(initialValue: startAt)
        #if DEBUG
        _answers = StateObject(wrappedValue: demo ? OnbAnswers.demo(exposure: demoExposure, goal: demoGoal) : OnbAnswers())
        #else
        _answers = StateObject(wrappedValue: OnbAnswers())
        #endif
    }

    var body: some View {
        ZStack {
            screen
                .id(step)
                .transition(.asymmetric(
                    insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                    removal:   .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
        }
        .animation(.easeOut(duration: 0.38), value: step)
        // Analytics: one screen per onboarding step.
        .onAppear { Analytics.screen("Onboarding · \(step.name)") }
        .onChange(of: step) { _, s in Analytics.screen("Onboarding · \(s.name)") }
        // Returning user: sign in, load their account, go straight in.
        .sheet(isPresented: $showSignIn) {
            AppBackground {
                OnbSignInScreen(onDone: { showSignIn = false; finish() })
            }
            .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder private var screen: some View {
        switch step {
        case .hook:
            AppBackground { OnbHookScreen(onStart: next, onSignIn: { showSignIn = true }) }
        case .welcome:
            AppBackground { OnbWelcomeScreen(onBack: back, onNext: next) }
        case .country:
            AppBackground { OnbCountryScreen(a: answers, onBack: back, onNext: next) }
        case .stage:
            AppBackground { OnbStageScreen(a: answers, onBack: back, onNext: next) }
        case .level:
            AppBackground { OnbLevelScreen(a: answers, onBack: back, onNext: next) }
        case .goal:
            AppBackground { OnbGoalScreen(a: answers, onBack: back, onNext: next) }
        case .exam:
            AppBackground { OnbExamScreen(a: answers, onBack: back, onNext: next) }
        case .start:
            AppBackground { OnbStartScreen(a: answers, onBack: back, onNext: next) }
        case .payoff:
            AppBackground { OnbPayoffScreen(a: answers, onBack: back, onNext: next) }
        case .why:
            OnbWhyScreen(onNext: next)
        case .specialties:
            AppBackground { OnbSpecialtiesScreen(a: answers, onBack: back, onNext: next) }
        case .daily:
            AppBackground { OnbDailyScreen(a: answers, onBack: back, onNext: next) }
        case .reminder:
            AppBackground { OnbReminderScreen(a: answers, onBack: back, onNext: next) }
        case .plan:
            AppBackground { OnbPlanScreen(a: answers, onNext: next) }
                .onAppear(perform: commit)
        case .save:
            // New account created → on to the Pro paywall.
            AppBackground { OnbSaveScreen(a: answers, onDone: next, onSignIn: { showSignIn = true }) }
        case .pro:
            // Right after sign-in: start the free trial, or close to carry on free.
            CurionPaywall(onClose: finish)
        }
    }

    /// Whether a step applies to this user's answers / account.
    private func applies(_ s: Step) -> Bool {
        switch s {
        case .exam:  return answers.goal?.isExam ?? false
        case .start: return answers.goal == .rotations
        case .save: return !sb.isSignedIn
        case .pro:  return sb.isSignedIn && !storeManager.isPro
        default:    return true
        }
    }

    private func next() {
        let all = Step.allCases
        guard let i = all.firstIndex(of: step),
              let n = all[(i + 1)...].first(where: applies) else { finish(); return }
        history.append(step)
        forward = true
        step = n
    }

    private func back() {
        forward = false
        if let prev = history.popLast() { step = prev; return }
        let all = Step.allCases
        if let i = all.firstIndex(of: step), i > 0, let p = all[..<i].last(where: applies) { step = p }
    }

    /// Save the answers into the profile (synced once an account binds).
    private func commit() {
        if let c = answers.country { app.country = c }
        if let s = answers.stage { app.position = s }
        if let l = answers.level { app.experience = l }
        if let g = answers.goal { app.trainingGoal = g.title }
        if !answers.specialties.isEmpty { app.specialtyInterests = answers.specialties }
        if let d = answers.daily { app.dailyGoalCases = d }
        if answers.goal == .rotations {
            let d = UserDefaults.standard
            d.set(answers.startKind, forKey: "cx.startKind")
            d.set(answers.startDate == nil ? nil : answers.startMonth.map { String(format: "%04d-%02d", answers.startYear, $0) },
                  forKey: "cx.startMonth")
        }
        if answers.hasExam, let exam = answers.examName {
            let d = UserDefaults.standard
            d.set(exam, forKey: "cx.examName")
            d.set(answers.examDate == nil ? nil : answers.examMonth.map { String(format: "%04d-%02d", answers.examYear, $0) },
                  forKey: "cx.examMonth")
        }
    }

    private func finish() {
        commit()
        withAnimation { app.finishOnboarding() }
    }
}

// MARK: - Shared chrome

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

// MARK: - 3b. Email sign-in (6-digit code)

struct EmailSignInSheet: View {
    /// Called after a verified code has bound the account. Onboarding uses this
    /// to advance the flow; callers elsewhere can ignore it.
    var onSignedIn: (() -> Void)? = nil
    /// DEBUG screenshots only: open on the code step.
    var debugCodeStage = false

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
            ZStack(alignment: .top) {
                // Soft Pokito shapes so the page never feels empty.
                GeometryReader { geo in
                    Circle().fill(CX.mustard).frame(width: 200, height: 200)
                        .position(x: geo.size.width + 30, y: 70)
                    Circle().stroke(CX.tomato.opacity(0.35), lineWidth: 2).frame(width: 140, height: 140)
                        .position(x: -20, y: 300)
                }
                .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        OnbWordmark(size: 22)
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(CX.ink)
                                .frame(width: 34, height: 34)
                                .background(CX.paper, in: Circle())
                                .overlay(Circle().stroke(CX.hairline, lineWidth: 1.5))
                        }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel("Close")
                    }

                    // Dr. Vix asks, like the onboarding questions.
                    HStack(alignment: .top, spacing: 12) {
                        PaywallVixFace(size: 56)
                        VStack(alignment: .leading, spacing: 5) {
                            onbEm(stage == .email ? "Sign in with *email*." : "Check your *inbox*.", size: 22)
                            Text(stage == .email
                                 ? "We'll send you a 6-digit code. No password needed."
                                 : "Enter the 6-digit code we sent to \(email.trimmingCharacters(in: .whitespaces)).")
                                .font(.system(size: 14)).foregroundStyle(CX.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(CX.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
                    }
                    .padding(.top, 34)

                    if stage == .email { emailStage } else { codeStage }

                    if let error {
                        Text(error).font(.system(size: 13)).foregroundStyle(CX.tomato)
                            .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                            .padding(.top, 12)
                    }

                    Spacer(minLength: 16)

                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill").font(.system(size: 11, weight: .bold))
                        Text("Your plan, scores and notes stay saved to your account.")
                    }
                    .font(.system(size: 12)).foregroundStyle(CX.muted)
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 14)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: stage)
            }
        }
        .onAppear {
            if debugCodeStage { email = "you@example.com"; code = "48"; stage = .code }
            focused = true
        }
        .presentationDragIndicator(.visible)
    }

    private var emailStage: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "envelope.fill").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(CX.blue, in: Circle())
                TextField("", text: $email, prompt: Text(verbatim: "you@example.com").foregroundColor(CX.muted))
                    .keyboardType(.emailAddress).textContentType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.send).onSubmit { if emailValid { Task { await send() } } }
                    .focused($focused)
                    .font(.system(size: 17)).foregroundStyle(CX.ink).tint(CX.ink)
            }
            .padding(.horizontal, 12).frame(height: 56)
            .background(CX.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(focused ? CX.ink : CX.hairline, lineWidth: 1.5))
            primaryButton("Send code", enabled: emailValid) { Task { await send() } }
        }
        .padding(.top, 26)
        .transition(.opacity.combined(with: .move(edge: .leading)))
    }

    private var codeStage: some View {
        VStack(spacing: 12) {
            // Six boxes over one hidden field (keeps one-time-code autofill).
            ZStack {
                TextField("", text: $code)
                    .keyboardType(.numberPad).textContentType(.oneTimeCode)
                    .focused($focused)
                    .foregroundStyle(.clear).tint(.clear)
                    .onChange(of: code) { _, v in
                        let clean = String(v.filter(\.isNumber).prefix(6))
                        if clean != v { code = clean }
                        if clean.count == 6 { Task { await verify() } }
                    }
                HStack(spacing: 8) {
                    ForEach(0..<6, id: \.self) { i in
                        let chars = Array(code)
                        let active = focused && i == min(chars.count, 5)
                        Text(i < chars.count ? String(chars[i]) : "")
                            .font(CX.serif(26, .semibold)).foregroundStyle(CX.ink)
                            .frame(maxWidth: .infinity).frame(height: 58)
                            .background(CX.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(active ? CX.mustard : (i < chars.count ? CX.ink : CX.hairline),
                                        lineWidth: active ? 2.2 : 1.5))
                    }
                }
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            primaryButton("Verify", enabled: code.count == 6) { Task { await verify() } }
            HStack(spacing: 18) {
                Button("Use a different email") { stage = .email; code = ""; error = nil; focused = true }
                Button("Resend code") { Task { await send() } }.disabled(busy)
            }
            .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(CX.ink)
            .padding(.top, 4)
        }
        .padding(.top, 26)
        .transition(.opacity.combined(with: .move(edge: .trailing)))
    }

    private func primaryButton(_ title: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                if busy { ProgressView().tint(CX.onCtaCream) } else { Text(title) }
            }
            .font(.system(size: 16.5, weight: .semibold)).foregroundStyle(enabled ? CX.onCtaCream : CX.muted)
            .frame(maxWidth: .infinity).frame(height: 54)
            // Solid even when disabled, so nothing shows through.
            .background(enabled ? CX.cta : Color.dyn(0xD9CFC4, 0x3A3140), in: Capsule())
        }
        .buttonStyle(PressStyle())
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
