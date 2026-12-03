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
    static let accentDk = CX.orangeDark
    static let primary = CX.ink                    // primary CTA
    static let primaryDk = Color(hex: 0x120C18)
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
    var body: some View {
        TimelineView(.animation) { tl in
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
                Circle().fill(CX.ink.opacity(0.85))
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
struct SimTalkingPatient: View {
    let image: String
    let speaking: Bool
    var width: CGFloat = 230
    /// Mouth centre as a fraction of the image (x,y), and mouth width as a fraction
    /// of the image width — tune these per character to sit over the drawn mouth.
    var mouthCenter: CGPoint = CGPoint(x: 0.5, y: 0.52)
    var mouthWidth: CGFloat = 0.11
    /// Face skin colour, sampled from the character, used to erase the drawn smile.
    var skin: Color = Color(red: 0.975, green: 0.618, blue: 0.329)

    // The imported cartoons share this aspect ratio (1349×1166).
    private let imgAspect: CGFloat = 1349.0 / 1166.0

    var body: some View {
        let height = width / imgAspect
        let mw = mouthWidth * width
        ZStack {
            Image(image).resizable().scaledToFill()
                .frame(width: width, height: height)
            if speaking {
                // Erase the drawn smile with a skin-matched patch so no static mouth
                // line shows through the animation.
                Ellipse().fill(skin)
                    .frame(width: mw * 1.75, height: mw * 1.05)
                    .position(x: mouthCenter.x * width, y: mouthCenter.y * height)
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !speaking)) { tl in
                    let t = tl.date.timeIntervalSinceReferenceDate
                    // Speech-like openness: two smooth sines → a natural mix of opens
                    // and half-opens, never a steady "O".
                    let raw = 0.50 + 0.32 * sin(t * 9.5) + 0.13 * sin(t * 15.0)
                    let open = max(0.12, min(1.0, raw))
                    let mh = mw * (0.16 + 0.38 * open)           // wider than tall, like real lips
                    let lipW = mw * 1.12, lipH = mh * 1.25
                    let teeth = min(1.0, max(0.0, (open - 0.20) / 0.30))   // continuous fade — no pop
                    let tongue = min(1.0, max(0.0, (open - 0.40) / 0.30))
                    ZStack {
                        Ellipse().fill(Color(red: 0.60, green: 0.27, blue: 0.25))       // lips
                            .frame(width: lipW, height: lipH)
                        Ellipse().fill(Color(red: 0.24, green: 0.10, blue: 0.10))       // opening
                            .frame(width: mw, height: mh)
                        Ellipse().fill(Color.white.opacity(0.92 * teeth))               // upper teeth
                            .frame(width: mw * 0.86, height: mh * 0.46)
                            .offset(y: -mh * 0.30)
                        Ellipse().fill(Color(red: 0.80, green: 0.36, blue: 0.36).opacity(0.85 * tongue)) // tongue
                            .frame(width: mw * 0.58, height: mh * 0.36)
                            .offset(y: mh * 0.26)
                    }
                    .compositingGroup()
                    .mask(Ellipse().frame(width: lipW, height: lipH))                   // keep teeth/tongue inside
                    .position(x: mouthCenter.x * width, y: mouthCenter.y * height)
                }
                .frame(width: width, height: height)
                .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height)
    }
}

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

struct SimOrb: View {
    var live: Bool
    var busy: Bool
    var action: () -> Void
    @State private var pulse = false
    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(CX.teal.opacity(0.22)).frame(width: 76, height: 76)
                    .scaleEffect(pulse ? 1.25 : 0.9).opacity(pulse ? 0 : 0.9)
                Circle().stroke(CX.teal.opacity(0.45), lineWidth: 2).frame(width: 66, height: 66)
                Circle()
                    .fill(RadialGradient(colors: [.white, CX.teal, CX.tealDark],
                                         center: .topLeading, startRadius: 2, endRadius: 44))
                    .frame(width: 50, height: 50)
                    .shadow(color: CX.teal.opacity(0.55), radius: busy ? 4 : 12)
                if busy { ProgressView().tint(.white) }
                else { Image(systemName: "mic.fill").font(.system(size: 18, weight: .bold)).foregroundStyle(.white) }
            }
        }
        .buttonStyle(.plain)
        .onAppear { if live { withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true } } }
        .onChange(of: live) { _, l in
            if l { withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { pulse = true } }
            else { withAnimation(.default) { pulse = false } }
        }
    }
}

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

/// Bottom-bar / ACT primary button.
struct SimBarButton: View {
    let icon: String
    let label: String
    var tint: Color = Sim.text
    var fill: Color = Sim.card
    var bordered: Bool = true
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 17, weight: .bold))
                Text(label).font(Sim.mono(9, .bold)).tracking(0.5)
            }
            .foregroundStyle(tint)
            .frame(width: 58, height: 52)
            .background(fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(bordered ? Sim.hair : .clear, lineWidth: 1.5))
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
                .foregroundStyle(selected ? (tone.fill == CX.mustard ? CX.ink : .white) : tone.deep)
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
            .foregroundStyle(tone.fill == CX.mustard ? CX.ink : .white)
            .frame(width: size, height: size)
            .background(CXTileBackground(color: tone.fill, pattern: tone.pattern, corner: size / 2))
    }
}

extension View {
    /// Paper card with a 2pt outline in the tone colour.
    func simOutlinedCard(_ tone: CXTone, corner: CGFloat = 20) -> some View {
        background(CX.paper, in: RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).stroke(tone.fill, lineWidth: 2))
            .shadow(color: CX.ink.opacity(0.04), radius: 8, y: 4)
    }
}
