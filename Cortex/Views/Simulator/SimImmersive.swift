import SwiftUI

// =============================================================================
// Simulator — design tokens. These map ONTO the app's own CX theme (mint/teal
// light palette + rounded fonts), so the immersive Simulator framework wears the
// exact same look as the rest of Cortex. Every Simulator view references Sim.*,
// so the whole module re-skins from here.
// =============================================================================

enum Sim {
    // Colours → the Curion print palette (cream paper, aubergine ink, print
    // accents) so the Simulator wears the same editorial look as the app.
    static let text    = CX.ink
    static let dim     = CX.muted
    static let faint   = CX.muted.opacity(0.6)
    static let card    = CX.paper
    static let hair    = CX.hairline
    static let accent  = CX.tomato                 // brand / orb
    static let primary = CX.cta                    // primary CTA
    static let ok      = CX.olive                  // "good" vitals
    static let warn    = CX.mustard
    static let danger  = CX.red

    // Back-compat aliases used across the Simulator views.
    static let glass   = CX.paper
    static let glass2  = CX.paper
    static let green   = CX.olive                  // LIVE dot / glow
    static let greenDk = CX.tealDark
    static let red     = CX.red
    static let amber   = CX.mustard
    static let blue    = CX.blue

    // Type → clean sans for UI text, editorial serif for titles.
    static func mono(_ s: CGFloat, _ w: Font.Weight = .bold) -> Font { .system(size: s, weight: w) }
    /// Display sizes (17pt+) use the editorial serif; smaller UI text stays sans.
    static func title(_ s: CGFloat, _ w: Font.Weight = .semibold) -> Font {
        s >= 17 ? .system(size: s, weight: w, design: .serif) : .system(size: s, weight: w == .bold ? .semibold : w)
    }

    /// Full-screen background — the Curion cream paper.
    static var background: some View {
        ZStack {
            CX.appBackground
            PaperGrain()
        }
        .ignoresSafeArea()
    }
}

// MARK: - Animated print disc (behind the patient portrait)
//
// A Bauhaus-style composition — a breathing mustard disc with slow concentric
// ripples, an orbiting steel-blue ring and a small tomato dot — continuous
// motion via TimelineView, so it's alive, not static.
struct SimBubble: View {
    var size: CGFloat = 260
    /// False on a hidden tab or a page covered by a full-screen cover (see
    /// `cxAnimationsLive`): the disc freezes instead of redrawing unseen.
    @Environment(\.cxAnimationsLive) private var live
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        // Slow, gentle motion: 30 fps looks the same as 120 and costs a quarter.
        // It used to redraw at the full display rate on every screen that shows
        // it (Home, case page, encounter), hidden tabs included.
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !live || reduceMotion)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let breathe = 1.0 + 0.035 * sin(t * 0.8)
            let dx = CGFloat(sin(t * 0.5)) * 5
            let dy = CGFloat(cos(t * 0.4)) * 5
            ZStack {
                // Ripples radiating outward (3 staggered rings).
                ForEach(0..<3, id: \.self) { i in
                    let phase = (t * 0.25 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                    Circle().stroke(CX.mustard.opacity(0.45 * (1 - phase)), lineWidth: 2)
                        .frame(width: size * (0.82 + 0.38 * phase), height: size * (0.82 + 0.38 * phase))
                }
                Circle().fill(CX.mustard)
                    .overlay(CXPattern(kind: .hatch, color: .white, opacity: 0.14, fadeFrom: .topTrailing)
                        .clipShape(Circle()))
                    .frame(width: size * 0.86, height: size * 0.86)
                    .scaleEffect(breathe)
                    .offset(x: dx * 0.4, y: dy * 0.4)
                Circle().stroke(CX.blue, lineWidth: 5)
                    .frame(width: size * 0.2, height: size * 0.2)
                    .offset(x: CGFloat(cos(t * 0.35)) * size * 0.5,
                            y: CGFloat(sin(t * 0.35)) * size * 0.5)
                Circle().fill(CX.tomato)
                    .frame(width: 12, height: 12)
                    .offset(x: size * 0.44 + dx * 1.5, y: -size * 0.30 + dy)
                Circle().fill(CX.inkFill.opacity(0.85))
                    .frame(width: 7, height: 7)
                    .offset(x: -size * 0.42 - dx, y: size * 0.36 - dy * 1.4)
            }
            .frame(width: size, height: size)
        }
    }
}

// MARK: - Talking patient avatar
//
// A flat cartoon patient whose MOUTH animates (open/close) while they speak, so
// they look like they're talking as they answer. Lightweight in-app rig (SwiftUI)
// — the mouth position/size is tunable per character via normalised coordinates.
// (A true Rive lip-sync rig can drop in later via the app's RiveRuntime.)

// MARK: - Vitals chip

struct SimVitalChip: View {
    let label: String
    let value: String?
    let status: SimVitalStatus
    var body: some View {
        VStack(spacing: 3) {
            Text(label).font(Sim.mono(10, .bold)).foregroundStyle(Sim.faint).tracking(0.8)
            Text(value ?? "–").font(Sim.mono(18, .bold)).foregroundStyle(status.color)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 9)
    }
}

enum SimVitalStatus { case normal, warn, danger
    var color: Color { switch self { case .normal: return Sim.ok; case .warn: return Sim.warn; case .danger: return Sim.danger } }
}

/// Standard-range colouring (generic adult thresholds; good enough for the strip).
enum SimVitalRules {
    static func hr(_ v: Int?) -> SimVitalStatus { guard let v else { return .normal }; return v < 50 || v > 120 ? .danger : (v < 60 || v > 100 ? .warn : .normal) }
    static func spo2(_ v: Int?) -> SimVitalStatus { guard let v else { return .normal }; return v < 92 ? .danger : (v < 95 ? .warn : .normal) }
    static func rr(_ v: Int?) -> SimVitalStatus { guard let v else { return .normal }; return v < 8 || v > 24 ? .danger : (v > 20 ? .warn : .normal) }
    static func temp(_ v: Double?) -> SimVitalStatus { guard let v else { return .normal }; return v >= 38.5 || v < 35 ? .danger : (v >= 37.8 ? .warn : .normal) }
    static func sbp(_ v: Int?) -> SimVitalStatus { guard let v else { return .normal }; return v < 90 || v > 180 ? .danger : (v < 100 || v > 160 ? .warn : .normal) }
}

// MARK: - The voice orb (teal, matching the brand)

// MARK: - Surfaces & controls (app card style)

struct SimGlass<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(padding)
            .background(Sim.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Sim.hair, lineWidth: 1))
    }
}

/// Selectable pill chip (route / frequency / options).
struct SimChip: View {
    let text: String
    var selected: Bool = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(CX.ink)
                .padding(.horizontal, 15).padding(.vertical, 9)
                .background(selected ? CX.mustard : Sim.card, in: Capsule())
                .overlay(Capsule().stroke(selected ? CX.mustard : CX.ink, lineWidth: 1.5))
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: selected)
        }.buttonStyle(.plain)
    }
}

// MARK: - Colour-outline kit (Order / Initial Treatment)

/// A category chip outlined in its tone colour; selected = filled with the tone.
struct SimToneChip: View {
    let text: String
    let tone: CXTone
    var selected: Bool = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected ? (tone.fill == CX.mustard ? CX.inkFixed : .white) : tone.deep)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(selected ? tone.fill : CX.paper))
                .overlay(Capsule().stroke(tone.fill, lineWidth: 2))
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: selected)
        }.buttonStyle(.plain)
    }
}

/// The tone's solid, patterned icon disc with a white glyph.
struct SimToneIcon: View {
    let icon: String
    let tone: CXTone
    var size: CGFloat = 44
    var body: some View {
        Image(systemName: icon).font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(tone.fill == CX.mustard ? CX.inkFixed : .white)
            .frame(width: size, height: size)
            .background(CXTileBackground(color: tone.fill, pattern: tone.pattern, corner: size / 2))
    }
}

extension View {
    /// Paper card with a 2pt outline in the tone colour.
    func simOutlinedCard(_ tone: CXTone, corner: CGFloat = 20) -> some View {
        background(CX.paper, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).stroke(tone.fill, lineWidth: 2))
            .shadow(color: CX.inkFixed.opacity(0.04), radius: 8, y: 4)
    }
}
