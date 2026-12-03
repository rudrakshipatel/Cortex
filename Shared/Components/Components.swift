import SwiftUI

// MARK: - Primary chunky button — Duolingo-style 3D "push" button
struct CXButton: View {
    var title: String
    var icon: String? = "arrow.right"
    var style: Style = .orange
    /// When false the button dims and stops responding — used by the onboarding
    /// screens to gate "Continue" on a selection.
    var enabled: Bool = true
    var action: () -> Void

    enum Style { case orange, teal, outline }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title)
                if let icon { Image(systemName: icon) }
            }
            .font(CX.heading(17))
            .foregroundStyle(style == .outline ? CX.ink : .white)
        }
        .buttonStyle(PushButtonStyle(face: face, lip: lip, outlined: style == .outline))
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .animation(.easeOut(duration: 0.18), value: enabled)
    }

    private var face: Color {
        switch style { case .orange: return CX.ink; case .teal: return CX.teal; case .outline: return CX.paper }
    }
    private var lip: Color {
        switch style { case .orange: return CX.orangeDark; case .teal: return CX.tealDark; case .outline: return CX.hairline }
    }
}

/// The Curion call-to-action: a full-width solid pill. Pressing gives a quick
/// springy squash plus a settling shadow. (`lip`/`depth`/`corner` are kept for
/// call-site compatibility.) A legacy orange face renders as solid ink.
struct PushButtonStyle: ButtonStyle {
    var face: Color
    var lip: Color
    var depth: CGFloat = 5
    var corner: CGFloat = 16
    var outlined = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let fill = outlined ? CX.paper : CX.ctaFace(face)
        return configuration.label
            .frame(maxWidth: .infinity)
            .padding(.vertical, 17)
            .background(Capsule(style: .continuous).fill(fill))
            .overlay(Capsule(style: .continuous).strokeBorder(outlined ? CX.ink : .clear, lineWidth: 1.5))
            .shadow(color: outlined ? .clear : CX.ink.opacity(pressed ? 0.08 : 0.18),
                    radius: pressed ? 3 : 10, y: pressed ? 1 : 6)
            .scaleEffect(pressed ? 0.97 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.62), value: pressed)
    }
}

/// Bouncy scale-down used for cards and secondary buttons.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

// MARK: - Celebration helpers (Duolingo-style)

/// A one-shot confetti burst. Drop it as an overlay when something is solved.
struct ConfettiBurst: View {
    private struct Piece: Identifiable {
        let id = UUID(); let angle: Double; let dist: CGFloat
        let color: Color; let rot: Double; let size: CGFloat
    }
    private let pieces: [Piece]
    @State private var go = false

    init(count: Int = 44) {
        let colors: [Color] = [CX.tomato, CX.olive, CX.mustard,
                               CX.blue, CX.ink, Color(hex: 0xE9B8A6)]
        pieces = (0..<count).map { i in
            Piece(angle: .random(in: 0..<360), dist: .random(in: 70...240),
                  color: colors[i % colors.count], rot: .random(in: 0..<360),
                  size: .random(in: 7...13))
        }
    }

    var body: some View {
        ZStack {
            ForEach(pieces) { p in
                RoundedRectangle(cornerRadius: 2).fill(p.color)
                    .frame(width: p.size, height: p.size * 1.4)
                    .rotationEffect(.degrees(p.rot + (go ? 260 : 0)))
                    .offset(x: go ? CGFloat(cos(p.angle * .pi / 180)) * p.dist : 0,
                            y: go ? CGFloat(sin(p.angle * .pi / 180)) * p.dist + 280 : 0)
                    .opacity(go ? 0 : 1)
            }
        }
        .onAppear { withAnimation(.easeOut(duration: 1.5)) { go = true } }
        .allowsHitTesting(false)
    }
}

/// A springy pop-in entrance for celebratory elements.
struct BounceIn: ViewModifier {
    var delay: Double = 0
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(shown ? 1 : 0.55)
            .opacity(shown ? 1 : 0)
            .onAppear {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.55).delay(delay)) { shown = true }
            }
    }
}
extension View {
    func bounceIn(delay: Double = 0) -> some View { modifier(BounceIn(delay: delay)) }
}

// MARK: - White rounded card
struct CXCard<Content: View>: View {
    var padding: CGFloat = 18
    var borderColor: Color = CX.hairline
    var fill: Color = CX.card
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .background(fill)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(borderColor, lineWidth: 1.5)
            )
            .shadow(color: CX.ink.opacity(0.04), radius: 8, y: 3)
    }
}

// MARK: - Small pill (XP, streak, mode)
struct CXPill: View {
    var systemImage: String? = nil
    var emoji: String? = nil
    var text: String
    var fill: Color = CX.paper
    var foreground: Color = CX.navy
    var border: Color = CX.hairline
    var body: some View {
        HStack(spacing: 6) {
            if let emoji { Text(emoji) }
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(CX.label(15))
        .foregroundStyle(foreground)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(fill, in: Capsule())
        .overlay(Capsule().stroke(border, lineWidth: 1.5))
    }
}

// MARK: - Section heading
struct SectionTitle: View {
    var text: String
    var body: some View {
        Text(text)
            .font(CX.title(24))
            .foregroundStyle(CX.navy)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Mentor insight card (Dr. Vix)
/// The revealed hint. An insight authored as several points is shown one at a
/// time — the player swipes to the next, so each lands on its own.
struct MentorCard: View {
    var text: String
    @State private var page = 0

    private var points: [String] { text.bulletPoints }
    private var index: Int { points.isEmpty ? 0 : min(page, points.count - 1) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            DrVix(pose: .idea, size: 46)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("MENTOR INSIGHT")
                        .font(CX.label(11))
                        .foregroundStyle(CX.orange)
                    Spacer(minLength: 0)
                    if points.count > 1 {
                        Text("\(index + 1)/\(points.count)")
                            .font(CX.label(11)).foregroundStyle(CX.navySoft)
                    }
                }
                if points.count > 1 {
                    // A nested page view: its own scroller takes the horizontal
                    // swipe, so the case pages underneath don't turn instead.
                    // The hidden copies size it to the tallest point — a paged
                    // TabView can't size itself to its content.
                    ZStack {
                        ForEach(points.indices, id: \.self) { i in
                            pointText(points[i]).opacity(0)
                        }
                        TabView(selection: $page) {
                            ForEach(points.indices, id: \.self) { i in
                                pointText(points[i]).tag(i)
                            }
                        }
                        .tabViewStyle(.page(indexDisplayMode: .never))
                    }
                    dots
                } else {
                    pointText(points.isEmpty ? text : points[0])
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(Color(hex: 0xF7E6C4), pattern: .hatch, corner: 18, patternColor: CX.mustard)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(CX.mustard.opacity(0.55), lineWidth: 1.5)
        )
    }

    private func pointText(_ s: String) -> some View {
        Text(s)
            .font(CX.body(15))
            .foregroundStyle(CX.navy)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dots: some View {
        HStack(spacing: 6) {
            ForEach(points.indices, id: \.self) { i in
                Capsule().fill(i == index ? CX.ink : CX.ink.opacity(0.22))
                    .frame(width: i == index ? 16 : 6, height: 6)
                    .animation(.spring(duration: 0.3), value: index)
            }
        }
    }
}

/// Dr. Vix's in-case hint — a Cortex Pro feature. Pro players tap to reveal it
/// (so it can't give the case away before they've thought about it); free
/// players see it locked (upgrade via GO PRO in the top bar).
struct MentorInsight: View {
    @EnvironmentObject var app: AppState
    @ObservedObject var session: CaseSession
    var text: String

    var body: some View {
        if app.isPro {
            if session.revealedMentorHints.contains(text) {
                MentorCard(text: text)
            } else {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { _ = session.revealedMentorHints.insert(text) }
                } label: {
                    MentorTeaserCard()
                }
                .buttonStyle(.plain)
            }
        } else {
            ProLockedMentorCard()
        }
    }
}

/// The unrevealed hint: tap it to show Dr. Vix's insight for this page.
private struct MentorTeaserCard: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                DrVix(pose: .idea, size: 46)
                Image(systemName: "hand.tap.fill").font(.system(size: 15, weight: .bold))
                    .foregroundStyle(CX.navySoft)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("MENTOR INSIGHT").font(CX.label(11)).foregroundStyle(CX.orange)
                Text("Tap to see mentor insight.")
                    .font(CX.body(14)).foregroundStyle(CX.navySoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(Color(hex: 0xFAEFD9), pattern: .dashes, corner: 18, patternColor: CX.mustard)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(CX.mustard.opacity(0.5), lineWidth: 1.5)
        )
    }
}

private struct ProLockedMentorCard: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                DrVix(pose: .idea, size: 46).opacity(0.45).grayscale(0.6)
                Image(systemName: "lock.fill").font(.system(size: 16, weight: .bold))
                    .foregroundStyle(CX.navySoft)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("MENTOR INSIGHT").font(CX.label(11)).foregroundStyle(CX.orange)
                Text("Dr. Vix's hints are a Curion Pro feature. Go Pro to unlock them on every case.")
                    .font(CX.body(14)).foregroundStyle(CX.navySoft)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Image(systemName: "crown.fill").font(.system(size: 12))
                    Text("Curion Pro").font(CX.label(12).weight(.bold))
                }
                .foregroundStyle(CX.teal)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cxTile(CX.paper, pattern: .dots, corner: 18, patternColor: CX.ink)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(CX.ink.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        )
    }
}

// MARK: - Page dots
struct PageDots: View {
    var count: Int
    var index: Int
    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == index ? CX.ink : CX.ink.opacity(0.18))
                    .frame(width: i == index ? 22 : 8, height: 8)
                    .animation(.spring(duration: 0.3), value: index)
            }
        }
    }
}

// MARK: - Trophy progress chip
struct TrophyChip: View {
    enum Kind { case bronze, silver, gold
        var color: Color {
            switch self {
            case .bronze: return Color(hex: 0xCD8B5A)
            case .silver: return CX.teal
            case .gold:   return CX.gold
            }
        }
    }
    var kind: Kind
    var value: Int
    var total: Int
    var body: some View {
        HStack(spacing: 5) {
            Text("\(value)/\(total)")
                .font(CX.label(12))
                .foregroundStyle(CX.navySoft)
            Image(systemName: "trophy.fill")
                .font(.system(size: 12))
                .foregroundStyle(kind.color)
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(kind.color.opacity(0.12), in: Capsule())
    }
}

// MARK: - Rich case card (animated patient + skill/difficulty + teaser)
struct CaseHeroCard: View {
    let clinicalCase: ClinicalCase
    let skill: SkillRank
    var costsEnergy: Bool = true
    var solved: Bool = false
    var kicker: String? = nil
    var solveTitle: String = "Solve the case"
    var showTeaser: Bool = true
    var onSolve: () -> Void

    var body: some View {
        CXCard(padding: 0) {
            VStack(spacing: 0) {
                heroImage
                    .frame(height: 216).frame(maxWidth: .infinity).clipped()
                    .overlay(alignment: .topLeading) {
                        if let kicker {
                            Text(kicker).cxKicker(CX.cream, size: 10)
                                .padding(.horizontal, 11).padding(.vertical, 6)
                                .background(CX.ink, in: Capsule())
                                .padding(12)
                        }
                    }
                VStack(spacing: 14) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Skill Level").font(CX.label(12)).foregroundStyle(CX.navySoft)
                            HStack(spacing: 6) {
                                Image(systemName: skill.icon).font(.system(size: 22)).foregroundStyle(skill.color)
                                Text(skill.name).font(CX.heading(18)).foregroundStyle(CX.navy)
                            }
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 6) {
                            Text("Difficulty Level").font(CX.label(12)).foregroundStyle(CX.navySoft)
                            difficultyPips
                        }
                    }
                    VStack(spacing: 6) {
                        Text(clinicalCase.specialty.uppercased()).cxKicker(CX.orange, size: 12)
                            .multilineTextAlignment(.center)
                        Text(clinicalCase.displayTitle).font(CX.title(24)).foregroundStyle(CX.navy)
                            .multilineTextAlignment(.center)
                        if showTeaser {
                            Text(clinicalCase.displayTeaser).font(CX.body(16)).foregroundStyle(CX.navySoft)
                                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Button(action: onSolve) {
                        HStack(spacing: 10) {
                            Image(systemName: solved ? "checkmark.seal.fill" : "play.fill")
                            Text(solved ? "Solved" : solveTitle)
                        }.font(CX.heading(18)).foregroundStyle(.white)
                    }
                    .buttonStyle(PushButtonStyle(face: solved ? CX.navySoft.opacity(0.4) : CX.orange,
                                                 lip: solved ? CX.navySoft.opacity(0.3) : CX.orangeDark))
                    .disabled(solved)
                }
                .padding(18)
            }
        }
    }

    /// The case's animated patient character (same cast and framing as the
    /// Simulator's random-case card) on a mustard hatch tile.
    private var heroImage: some View {
        ZStack(alignment: .top) {
            CXTileBackground(color: CX.mustard, pattern: .hatch, corner: 0)
            SimAvatarWebView(htmlName: clinicalCase.avatarName, speaking: false)
                .aspectRatio(1349.0 / 1166.0, contentMode: .fit)
                .scaleEffect(1.18, anchor: .top)
                .padding(.top, 8)
                .allowsHitTesting(false)
        }
    }

    /// The authored difficulty label (e.g. "Intern") when the case declares one,
    /// otherwise the 1–5 pips.
    @ViewBuilder private var difficultyPips: some View {
        if let label = clinicalCase.difficultyLabel?.trimmed, !label.isEmpty {
            Text(label.uppercased()).font(CX.label(11)).foregroundStyle(CX.navy)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(CX.gold.opacity(0.25), in: Capsule())
        } else {
            let palette: [Color] = [CX.olive, Color(hex: 0xA9B56E),
                                    CX.mustard, Color(hex: 0xE08A6E), CX.tomato]
            let level = clinicalCase.difficultyLevel
            HStack(spacing: 5) {
                ForEach(0..<5, id: \.self) { i in
                    Capsule().fill(palette[i].opacity(i < level ? 1 : 0.3)).frame(width: 20, height: 9)
                }
            }
        }
    }
}
