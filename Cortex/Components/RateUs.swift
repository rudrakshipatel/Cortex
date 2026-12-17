import SwiftUI
import UIKit
import StoreKit

// =============================================================================
// Rate-us banner (sent from Admin ▸ Notifications ▸ Rate us)
//
// • The server keeps the newest rate-us broadcast id (latest_rate_us()). The app
//   checks on launch / foreground, and an open app also gets a silent push, so it
//   appears straight away. Each device shows each broadcast once, and never
//   again after the person taps Done (user rule 2026-12-13: past raters aren't
//   asked again; "Maybe later" people are asked on the next rate-us send).
// • Never interrupts a case: CaseFlow and SimEncounterView call `.rateUsHold()`,
//   so the banner waits until the case (including its debrief) is closed.
// • Design: "Ward applause" (user's design, 13 Dec 2026). Apple's own star
//   pop-up (AppStore.requestReview) opens over the middle of the screen; a
//   backup "Rate Curion → Open App Store" card sits behind it for when Apple
//   skips its pop-up (max 3×/year, no callback). Done → thank-you state.
// • Store rules (Apple 5.6.1): everyone sees the same screen; we never ask
//   "do you like the app?" first and never ask for an Apple ID.
// • Shown in its own window above the app (but below system alerts, so
//   Apple's pop-up still lands on top).
// =============================================================================

@MainActor
final class RateUsCenter: ObservableObject {
    static let shared = RateUsCenter()
    private init() {}

    private let seenKey = "cx.rateUsSeenId"
    /// Set once the person taps Done — they're never shown rate-us again.
    private let doneKey = "cx.rateUsDone"
    private var pendingId: String?
    private var holds = 0
    private var window: UIWindow?
    /// MainTabView is on screen (not onboarding / launch animation).
    var mainReady = false { didSet { if mainReady { schedulePresent() } } }

    /// Only people who have finished at least one case are asked.
    private var eligible: Bool { UserDefaults.standard.integer(forKey: "cx.casesFinished") > 0 }

    // MARK: Inputs

    /// Launch / foreground check against the server.
    func refresh() async {
        guard let id = await SupabaseService.shared.latestRateUsId() else { return }
        offer(id)
    }

    /// A silent push (or the launch check) delivered a broadcast id.
    func offer(_ id: String) {
        guard !id.isEmpty, !UserDefaults.standard.bool(forKey: doneKey),
              id != UserDefaults.standard.string(forKey: seenKey) else { return }
        pendingId = id
        schedulePresent()
    }

    /// A case screen appeared / disappeared.
    func hold() { holds += 1 }
    func release() {
        holds = max(0, holds - 1)
        if holds == 0 { schedulePresent(after: 1.0) }   // let the cover finish closing
    }

    // MARK: Presenting

    private func schedulePresent(after delay: Double = 0.6) {
        guard pendingId != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.presentIfPossible() }
    }

    private func presentIfPossible() {
        guard let id = pendingId, window == nil, holds == 0, mainReady, eligible,
              UIApplication.shared.applicationState == .active,
              let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
        else { return }

        let dark = UserDefaults.standard.bool(forKey: "darkMode")
        let host = UIHostingController(rootView:
            WardApplauseView(onClose: { [weak self] done in self?.finish(id, rated: done) })
                .preferredColorScheme(dark ? .dark : .light))
        host.view.backgroundColor = .clear
        let w = UIWindow(windowScene: scene)
        // Above the app (and any sheet/cover), below system alerts — Apple's
        // review pop-up must appear on top of this screen.
        w.windowLevel = .normal + 1
        w.backgroundColor = .clear
        w.rootViewController = host
        w.overrideUserInterfaceStyle = dark ? .dark : .light
        w.makeKeyAndVisible()
        window = w
        Analytics.capture("rate_us_shown", ["broadcast": id])
    }

    /// `done` = Done → thank-you → Back to my patients; false = Maybe later.
    private func finish(_ id: String, rated done: Bool) {
        UserDefaults.standard.set(id, forKey: seenKey)
        if done { UserDefaults.standard.set(true, forKey: doneKey) }
        pendingId = nil
        Analytics.capture(done ? "rate_us_done" : "rate_us_later", ["broadcast": id])
        UIView.animate(withDuration: 0.25, animations: { self.window?.alpha = 0 }) { _ in
            self.window?.isHidden = true
            self.window = nil
        }
    }
}

extension View {
    /// Put on a case screen: the rate-us banner waits until it closes.
    func rateUsHold() -> some View {
        onAppear { RateUsCenter.shared.hold() }
            .onDisappear { RateUsCenter.shared.release() }
    }
}

// MARK: - "Ward applause" screen

struct WardApplauseView: View {
    /// true = finished via Done → thank-you; false = Maybe later.
    var onClose: (Bool) -> Void
    /// Debug screenshots only: open on the thank-you state.
    var startThanked = false

    @Environment(\.colorScheme) private var scheme
    @State private var appeared = false
    @State private var thanked = false
    @State private var bounce = false

    private var dark: Bool { scheme == .dark }
    private var bg: Color { dark ? Color(hex: 0x1A121E) : Color(hex: 0xF8F0E7) }
    private var ink: Color { dark ? Color(hex: 0xF6ECE1) : CX.inkFixed }
    private var muted: Color { dark ? Color(hex: 0xB3A7B8) : Color(hex: 0x6E6470) }
    private var bubble: Color { dark ? Color(hex: 0x24172D) : Color(hex: 0xFCF7F1) }
    private static let wardPurple = Color(hex: 0x5B3E8E)
    private static let rainbow: [Color] = [CX.tomato, CX.mustard, CX.olive, CX.blue, wardPurple]

    var body: some View {
        GeometryReader { geo in
            // Laid out on the 402×874 design canvas, scaled to the phone.
            let sx = geo.size.width / 402, sy = geo.size.height / 874, k = min(sx, sy)
            ZStack {
                bg.ignoresSafeArea()
                if thanked { confetti(sx: sx, sy: sy, k: k) }

                // Top row of patients
                patient(1, x: 22, y: 74, d: 92, CX.mustard, -6, sx, sy, k)
                patient(3, x: 154, y: 58, d: 96, CX.blue, 2, sx, sy, k)
                patient(5, x: 290, y: 78, d: 90, CX.olive, 7, sx, sy, k)

                Text(thanked ? "🎉 Thank you, doctor!" : "👏 You treated us well!")
                    .font(.system(size: 14 * k, weight: .semibold))
                    .foregroundStyle(ink)
                    .padding(.horizontal, 14 * k).padding(.vertical, 10 * k)
                    .background(RoundedRectangle(cornerRadius: 18 * k).fill(bubble)
                        .shadow(color: CX.inkFixed.opacity(0.12), radius: 6 * k, y: 6 * k))
                    .position(x: geo.size.width / 2, y: (168 + 19) * sy)

                (Text(thanked ? "The whole ward\nsays " : "Now it’s your turn\nto rate ")
                    + Text(thanked ? "thanks." : "us.").foregroundColor(CX.tomato))
                    .font(CX.serif(27 * k, .bold))
                    .foregroundStyle(ink)
                    .multilineTextAlignment(.center)
                    .lineSpacing(-2)
                    .position(x: geo.size.width / 2, y: (222 + 30) * sy)

                if thanked { thankYouMiddle(geo: geo, sy: sy, k: k) } else { backupCard(geo: geo, sy: sy, k: k) }

                // Bottom row of patients
                patient(7, x: 26, y: 604, d: 80, CX.tomato, -4, sx, sy, k)
                patient(9, x: 160, y: 616, d: 84, CX.mustard, 3, sx, sy, k)
                patient(11, x: 296, y: 600, d: 80, Self.wardPurple, 6, sx, sy, k)

                buttons(geo: geo, sy: sy, k: k)
            }
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared ? 1 : 0.97)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.3)) { appeared = true }
            if startThanked { thanked = true; return }
            // Apple's own star pop-up, right after the screen appears. Apple
            // decides whether it actually shows (max 3×/year); the backup card
            // underneath covers the times it doesn't.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if let scene = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive }) {
                    AppStore.requestReview(in: scene)
                }
            }
        }
    }

    // MARK: Pieces

    private func patient(_ n: Int, x: CGFloat, y: CGFloat, d: CGFloat, _ color: Color, _ rot: Double,
                         _ sx: CGFloat, _ sy: CGFloat, _ k: CGFloat) -> some View {
        let size: CGFloat = d * k
        let lift: CGFloat = bounce ? -14 * sy : 0
        let center = CGPoint(x: (x + d / 2) * sx, y: (y + d / 2) * sy)
        let delay: Double = Double(n) * 0.03
        let avatar: some View = Image("ward-patient-\(n)")
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .background(color)
            .clipShape(Circle())
        return avatar
            .shadow(color: CX.inkFixed.opacity(0.16), radius: 6 * k, y: 6 * k)
            .rotationEffect(.degrees(rot))
            .offset(y: lift)
            .animation(.spring(response: 0.35, dampingFraction: 0.45).delay(delay), value: bounce)
            .position(center)
            .accessibilityHidden(true)
    }

    /// Sits behind Apple's pop-up (same footprint). When Apple skips its stars,
    /// this is what the player sees.
    private func backupCard(geo: GeometryProxy, sy: CGFloat, k: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6 * k) {
                ForEach(0..<5, id: \.self) { _ in
                    Image(systemName: "star.fill").font(.system(size: 27 * k)).foregroundStyle(CX.mustard)
                }
            }
            Text("Rate Curion").font(CX.serif(22 * k, .bold)).foregroundStyle(ink).padding(.top, 12 * k)
            Text("Opens the App Store review page.")
                .font(.system(size: 13.5 * k)).foregroundStyle(muted).padding(.top, 4 * k)
            Button {
                Analytics.capture("rate_us_open_store")
                UIApplication.shared.open(CX.rateURL)
            } label: {
                HStack(spacing: 10 * k) {
                    Image(systemName: "star.fill").font(.system(size: 16 * k)).foregroundStyle(CX.mustard)
                    Text("Open App Store").font(.system(size: 17 * k, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity).frame(height: 52 * k)
                .background(Capsule().fill(CX.inkFixed))
                .shadow(color: CX.inkFixed.opacity(0.22), radius: 8 * k, y: 8 * k)
            }
            .buttonStyle(.plain)
            .padding(.top, 16 * k)
        }
        .padding(.vertical, 22 * k).padding(.horizontal, 18 * k)
        .frame(width: 278 * k)
        .background(RoundedRectangle(cornerRadius: 24 * k).fill(dark ? Color(hex: 0x24172D) : Color(hex: 0xFCF7F1))
            .shadow(color: CX.inkFixed.opacity(0.16), radius: 13 * k, y: 10 * k))
        .position(x: geo.size.width / 2, y: (316 + 96) * sy)
    }

    private func thankYouMiddle(geo: GeometryProxy, sy: CGFloat, k: CGFloat) -> some View {
        VStack(spacing: 16 * k) {
            ZStack(alignment: .bottom) {
                Circle().fill(CX.mustard)
                    .overlay(Hatch().stroke(CX.inkFixed.opacity(0.07), lineWidth: 2 * k).clipShape(Circle()))
                Image("DrVix").resizable().scaledToFit()
                    .frame(height: 160 * k).offset(y: 10 * k)
            }
            .frame(width: 150 * k, height: 150 * k)
            .clipShape(Circle())
            HStack(spacing: 4 * k) {
                ForEach(0..<5, id: \.self) { i in
                    Image(systemName: "star.fill").font(.system(size: 24 * k)).foregroundStyle(Self.rainbow[i])
                }
            }
        }
        .transition(.scale(scale: 0.8).combined(with: .opacity))
        .position(x: geo.size.width / 2, y: (330 + 100) * sy)
    }

    @ViewBuilder private func buttons(geo: GeometryProxy, sy: CGFloat, k: CGFloat) -> some View {
        if thanked {
            VStack(spacing: 0) {
                Text("You just helped the next student find Curion.")
                    .font(.system(size: 13.5 * k)).foregroundStyle(muted)
                    .multilineTextAlignment(.center)
                    .padding(.bottom, 40 * sy)
                pill("Back to my patients", k: k) { onClose(true) }
            }
            .padding(.horizontal, 24)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 12)
        } else {
            VStack(spacing: 14 * k) {
                pill("Done", k: k) {
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) { thanked = true }
                    bounce = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { bounce = false }
                }
                Button("Maybe later") { onClose(false) }
                    .font(.system(size: 16 * k, weight: .semibold))
                    .foregroundStyle(muted)
            }
            .padding(.horizontal, 24)
            .position(x: geo.size.width / 2, y: (722 + 52) * sy)
        }
    }

    private func pill(_ title: String, k: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 19 * k, weight: .semibold))
                .foregroundStyle(dark ? Color(hex: 0x1A121E) : .white)
                .frame(maxWidth: .infinity).frame(height: 58 * k)
                .background(Capsule().fill(dark ? Color(hex: 0xF5ECE2) : CX.inkFixed))
                .shadow(color: CX.inkFixed.opacity(0.22), radius: 8 * k, y: 8 * k)
        }
        .buttonStyle(.plain)
    }

    /// Falling confetti stars on the thank-you state.
    private func confetti(sx: CGFloat, sy: CGFloat, k: CGFloat) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { tl in
            Canvas { ctx, size in
                let t = tl.date.timeIntervalSinceReferenceDate
                for (i, p) in ConfettiStar.all.enumerated() {
                    let fall = (t * p.speed + p.phase).truncatingRemainder(dividingBy: 1.0)
                    let y = (p.y + fall * 120) * sy
                    let x = p.x * sx + CGFloat(sin(t * 1.3 + Double(i))) * 6
                    var c = ctx
                    c.translateBy(x: x, y: y)
                    c.rotate(by: .degrees(p.rot + t * 20 * (i.isMultiple(of: 2) ? 1 : -1)))
                    let s = p.size * k
                    c.fill(StarShape().path(in: CGRect(x: -s / 2, y: -s / 2, width: s, height: s)),
                           with: .color(Self.rainbow[p.color]))
                }
            }
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }
}

private struct ConfettiStar {
    let x: CGFloat, y: CGFloat, color: Int, size: CGFloat, rot: Double, speed: Double, phase: Double
    // Positions from the design (402×874 canvas).
    static let all: [ConfettiStar] = [
        .init(x: 30, y: 40, color: 0, size: 18, rot: -10, speed: 0.12, phase: 0.1),
        .init(x: 120, y: 30, color: 1, size: 14, rot: 12, speed: 0.10, phase: 0.5),
        .init(x: 250, y: 36, color: 2, size: 16, rot: 0, speed: 0.11, phase: 0.3),
        .init(x: 350, y: 50, color: 3, size: 18, rot: -12, speed: 0.13, phase: 0.7),
        .init(x: 60, y: 300, color: 4, size: 14, rot: 8, speed: 0.09, phase: 0.2),
        .init(x: 340, y: 290, color: 1, size: 16, rot: 0, speed: 0.12, phase: 0.9),
        .init(x: 20, y: 560, color: 1, size: 14, rot: 0, speed: 0.10, phase: 0.4),
        .init(x: 370, y: 580, color: 0, size: 14, rot: 10, speed: 0.11, phase: 0.6),
        .init(x: 80, y: 700, color: 2, size: 12, rot: 0, speed: 0.12, phase: 0.8),
        .init(x: 320, y: 690, color: 4, size: 12, rot: 0, speed: 0.10, phase: 0.0),
    ]
}

/// Five-point star matching the design's SVG star.
private struct StarShape: Shape {
    func path(in r: CGRect) -> Path {
        let pts: [(CGFloat, CGFloat)] = [(12, 2.6), (14.9, 8.5), (21.4, 9.4), (16.7, 14), (17.8, 20.5),
                                         (12, 17.4), (6.2, 20.5), (7.3, 14), (2.6, 9.4), (9.1, 8.5)]
        var p = Path()
        for (i, (x, y)) in pts.enumerated() {
            let pt = CGPoint(x: r.minX + x / 24 * r.width, y: r.minY + y / 24 * r.height)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// Diagonal hatch for Dr. Vix's mustard circle.
private struct Hatch: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        var x = -r.height
        while x < r.width {
            p.move(to: CGPoint(x: x, y: r.maxY)); p.addLine(to: CGPoint(x: x + r.height, y: r.minY))
            x += 9
        }
        return p
    }
}
