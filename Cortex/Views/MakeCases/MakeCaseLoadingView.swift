import SwiftUI

// =============================================================================
// Make Your Own Cases — "Dr. Vix is writing your case".
// Dr. Vix writes while a patient slowly comes into focus behind him, and the five
// steps tick through as the server reports them (Searching the library → Choosing
// the diagnosis → Writing the story → Setting findings → Safety check). It takes
// a minute or two; the player can leave and a "Your case is ready" notification
// brings them back. The steps follow the server's real stage — nothing is faked.
// =============================================================================

struct MakeCaseLoadingView: View {
    @ObservedObject var myCases: MakeCasesStore
    let jobId: String
    var onClose: () -> Void
    var onPlay: (SimCase) -> Void
    var onRetry: (UserCaseItem) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stepStarted = Date()
    @State private var lastStep = -1
    @State private var celebrated = false

    private var item: UserCaseItem? { myCases.item(jobId) }
    private var step: Int { item?.status == .ready ? 5 : MakeCaseSteps.index(for: item?.stage) }
    private var labels: [String] { MakeCaseSteps.labels(for: item) }

    /// A stand-in patient while the case is written (stable per case); the real
    /// patient once it's ready.
    private var avatarName: String {
        if let c = item?.simCase { return c.avatarName }
        let n = jobId.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return "patient-\(n % 30 + 1)"
    }

    var body: some View {
        AppBackground {
            VStack(spacing: 0) {
                HStack {
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .heavy)).foregroundStyle(CX.ink)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(CX.paper))
                            .overlay(Circle().stroke(CX.hairline, lineWidth: 1.5))
                    }
                    .buttonStyle(PressStyle()).accessibilityLabel("Close")
                    Spacer()
                }
                .padding(.horizontal, 18).padding(.top, 8)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 18) {
                        switch item?.status {
                        case .failed?: failedBody
                        case .ready?: readyBody
                        default: writingBody
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 30)
                    .frame(maxWidth: 560).frame(maxWidth: .infinity)
                }
            }
        }
        .onChange(of: step) { _, s in
            stepStarted = Date()
            if s > lastStep && lastStep >= 0 && s < 5 { Feedback.accent(.soft) }
            lastStep = s
        }
        .onChange(of: item?.status) { _, st in
            if st == .ready && !celebrated { celebrated = true; Feedback.play(.correctAnswer) }
        }
        .onAppear { lastStep = step }
    }

    // MARK: Writing

    private var writingBody: some View {
        VStack(spacing: 18) {
            Text("DR. VIX IS WRITING YOUR CASE").cxKicker(CX.orange, size: 11).padding(.top, 2)
            stage(progress: progressValue(now: Date()))
            Text(item?.topic ?? "Your case").font(CX.title(26)).foregroundStyle(CX.ink)
                .multilineTextAlignment(.center)
            stepsCard
            TimelineView(.periodic(from: .now, by: 0.5)) { tl in
                progressBar(progressValue(now: tl.date))
            }
            Text("Usually 1–2 minutes. You can leave — we'll send you a notification when it's ready.")
                .font(CX.body(13.5)).foregroundStyle(CX.muted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onClose) {
                Text("Keep browsing").font(CX.heading(17)).foregroundStyle(CX.ink)
                    .frame(maxWidth: .infinity).frame(height: 52)
                    .background(CX.paper, in: Capsule())
                    .overlay(Capsule().stroke(CX.ink, lineWidth: 2))
            }
            .buttonStyle(PressStyle())
        }
    }

    /// Steps done + a slow creep inside the current step so the bar never stalls.
    private func progressValue(now: Date) -> Double {
        let done = Double(min(step, 5))
        let t = now.timeIntervalSince(stepStarted)
        let inner = 0.85 * (1 - exp(-t / 18))
        return min(1, (done + (step >= 5 ? 0 : inner)) / 5)
    }

    private func stage(progress: Double) -> some View {
        ZStack {
            SimBubble(size: 230)
            SimAvatarWebView(htmlName: avatarName, speaking: false)
                .aspectRatio(1349.0 / 1166.0, contentMode: .fit)
                .frame(height: 210)
                .blur(radius: reduceMotion ? 3 : 3 + max(0, (1 - progress) * 6))
                .opacity(0.15 + 0.45 * progress)
                .saturation(0.6)
                .animation(.easeInOut(duration: 1.2), value: progress)
                .allowsHitTesting(false)
            VixClip(anim: .writing, size: 112, fallback: .idea)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .offset(x: -4, y: 10)
                .allowsHitTesting(false)
        }
        .frame(height: 232).frame(maxWidth: .infinity)
    }

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<5, id: \.self) { i in
                HStack(spacing: 12) {
                    stepMark(i)
                    Text(labels[i])
                        .font(.system(size: 15, weight: i == step ? .bold : .medium))
                        .foregroundStyle(i <= step ? CX.ink : CX.muted)
                    Spacer(minLength: 0)
                    if i == step {
                        Text("NOW").font(.system(size: 9, weight: .heavy)).kerning(0.8).foregroundStyle(CX.inkFixed)
                            .padding(.horizontal, 7).padding(.vertical, 3).background(CX.mustard, in: Capsule())
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(.vertical, 10)
                if i < 4 {
                    Rectangle().fill(i < step ? CX.olive : CX.hairline).frame(width: 2, height: 10)
                        .padding(.leading, 12)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CX.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(CX.hairline, lineWidth: 1.5))
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: step)
    }

    @ViewBuilder private func stepMark(_ i: Int) -> some View {
        ZStack {
            if i < step {
                Circle().fill(CX.olive)
                Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
            } else if i == step {
                Circle().fill(CX.mustard.opacity(0.25))
                Circle().stroke(CX.mustard, lineWidth: 2)
                PulsingDot(still: reduceMotion)
            } else {
                Circle().stroke(CX.hairline, lineWidth: 1.8)
            }
        }
        .frame(width: 26, height: 26)
    }

    private func progressBar(_ p: Double) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(CX.hairline)
                Capsule().fill(CX.mustard).frame(width: max(12, g.size.width * p))
                    .animation(.easeInOut(duration: 0.5), value: p)
            }
        }
        .frame(height: 8)
        .accessibilityElement().accessibilityLabel("Progress").accessibilityValue("\(Int(p * 100)) percent")
    }

    // MARK: Ready

    private var readyBody: some View {
        VStack(spacing: 16) {
            Text("YOUR CASE IS READY").cxKicker(CX.olive, size: 11).padding(.top, 2)
            ZStack {
                SimBubble(size: 230)
                SimAvatarWebView(htmlName: avatarName, speaking: false)
                    .aspectRatio(1349.0 / 1166.0, contentMode: .fit)
                    .frame(height: 210).allowsHitTesting(false)
                VixClip(anim: .wave, size: 104, fallback: .cheer)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .offset(x: -4, y: 10).allowsHitTesting(false)
            }
            .frame(height: 232).frame(maxWidth: .infinity)
            .transition(.opacity)
            Text(item?.displayTitle ?? "Your case").font(CX.title(26)).foregroundStyle(CX.ink)
                .multilineTextAlignment(.center)
            if let c = item?.simCase {
                CXToneCard(tone: .mustard) {
                    VStack(alignment: .leading, spacing: 10) {
                        row("Patient", "\(c.patientName), \(c.patientAgeText), \(c.patientSex)")
                        row("Chief complaint", "“\(c.chiefComplaint)”")
                        row("Difficulty", item?.levelText ?? c.difficulty)
                        row("Case time", "\(c.countdownMinutes) minutes")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text("Saved in My cases — replay it any time.")
                .font(CX.label(12)).foregroundStyle(CX.muted)
            if let c = item?.simCase {
                Button { onPlay(c) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "play.fill")
                        Text("See My Patient")
                    }
                    .font(CX.heading(18)).foregroundStyle(CX.onCta)
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
            }
            Button(action: onClose) {
                Text("Later").font(CX.heading(16)).foregroundStyle(CX.ink).frame(maxWidth: .infinity).frame(height: 44)
            }
            .buttonStyle(PressStyle())
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(k.uppercased()).cxKicker(CX.inkFixed.opacity(0.65), size: 10).frame(width: 120, alignment: .leading)
                .padding(.top, 3)
            Text(v).font(CX.body(15)).foregroundStyle(CX.inkFixed)
            Spacer(minLength: 0)
        }
    }

    // MARK: Failed

    private var failedBody: some View {
        VStack(spacing: 16) {
            VixClip(anim: .thinking, size: 150, fallback: .idea).padding(.top, 20)
            Text("Couldn't finish this case").font(CX.title(26)).foregroundStyle(CX.ink)
                .multilineTextAlignment(.center)
            Text(item?.errorMessage ?? "Dr. Vix couldn't finish this one. Please try again.")
                .font(CX.body(15)).foregroundStyle(CX.muted).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Label("You haven't been charged.", systemImage: "checkmark.shield.fill")
                .font(CX.label(12)).foregroundStyle(CX.olive)
            if let item {
                Button { onRetry(item) } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.clockwise")
                        Text(item.errorCode == "not_enough_info" ? "Try with a PDF" : "Try again")
                    }
                    .font(CX.heading(18)).foregroundStyle(CX.onCta)
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                }
                .buttonStyle(PushButtonStyle(face: CX.orange, lip: CX.orangeDark))
            }
            Button(action: onClose) {
                Text("Close").font(CX.heading(16)).foregroundStyle(CX.ink).frame(maxWidth: .infinity).frame(height: 44)
            }
            .buttonStyle(PressStyle())
        }
    }
}

/// The current step's breathing dot.
private struct PulsingDot: View {
    var still: Bool
    @State private var on = false
    var body: some View {
        Circle().fill(CX.mustard).frame(width: 9, height: 9)
            .scaleEffect(still ? 1 : (on ? 1.25 : 0.75))
            .opacity(still ? 1 : (on ? 1 : 0.6))
            .onAppear {
                guard !still else { return }
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { on = true }
            }
    }
}
