import SwiftUI

/// Curion design system — an editorial, warm-paper look: cream paper, deep
/// aubergine ink, and a small set of saturated print accents (tomato, mustard,
/// steel blue, olive). High-contrast serif display type over a clean sans.
///
/// Token NAMES are kept from the original system so every screen re-skins from
/// here without touching its layout or logic; only the VALUES changed.
enum CX {

    // MARK: Legal links (open the hosted pages)
    static let termsURL   = URL(string: "https://www.cortexcases.com/terms")!
    static let privacyURL = URL(string: "https://www.cortexcases.com/privacy")!
    /// Player feedback survey (Google Form), opened from the Me tab.
    static let feedbackURL = URL(string: "https://docs.google.com/forms/d/e/1FAIpQLSc7iu98VDG4CHxWW9Q3AuNn8h2oYjuULdNTEkPoPl4nrqSfYg/viewform")!

    /// "Curion • v1.0.4" — read from the bundle so it tracks MARKETING_VERSION
    /// instead of drifting out of date in two hand-edited strings.
    static var versionLabel: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        return "Curion • v\(v ?? "1.0")"
    }

    // MARK: Print palette (new names)
    static let ink        = Color(hex: 0x241A2E)   // deep aubergine — text, CTAs, tab bar
    static let inkSoft    = Color(hex: 0x3A2E44)
    static let cream      = Color(hex: 0xF8F0E7)   // paper
    static let creamCard  = Color(hex: 0xF4E7D3)   // warm cream card (case Basic Info page)
    static let paper      = Color(hex: 0xFCF7F1)   // raised paper (cards)
    static let tomato     = Color(hex: 0xC4432F)
    static let mustard    = Color(hex: 0xE3A23E)
    static let blue       = Color(hex: 0x33719F)
    static let olive      = Color(hex: 0x667A2E)
    static let muted      = Color(hex: 0x6E6470)   // secondary text (grey-plum)
    static let purple     = Color(hex: 0x6A4C93)   // Insights button

    // MARK: Core palette (original names → print values)
    static let teal       = olive                  // brand / "correct"
    static let tealDark   = Color(hex: 0x52641F)
    static let tealSoft   = Color(hex: 0xE7EAD3)   // tinted fills
    static let orange     = tomato                 // accent / selection
    static let orangeDark = Color(hex: 0xA33524)
    static let orangeSoft = Color(hex: 0xF5DDD3)
    static let navy       = ink                    // headings
    static let navySoft   = muted                  // secondary text
    static let gold       = mustard                // stat numbers / XP
    static let red        = Color(hex: 0xC43A2C)   // wrong / incorrect
    static let slate      = Color(hex: 0x8F8590)   // neutral — no verdict either way

    // MARK: Surfaces
    static let bgTop      = cream
    static let bgBottom   = Color(hex: 0xF5EADF)
    static let card       = paper
    static let hairline   = Color(hex: 0xE3D7CA)

    // MARK: Gradients (kept as gradients for API compatibility; nearly flat)
    static var appBackground: LinearGradient {
        LinearGradient(colors: [bgTop, bgBottom], startPoint: .top, endPoint: .bottom)
    }
    static let warmTop    = bgTop
    static let warmBottom = bgBottom
    static var warmBackground: LinearGradient { appBackground }
    /// The primary call-to-action fill — Curion CTAs are solid ink.
    static var orangeButton: LinearGradient {
        LinearGradient(colors: [inkSoft, ink], startPoint: .top, endPoint: .bottom)
    }
    static var tealButton: LinearGradient {
        LinearGradient(colors: [olive, tealDark], startPoint: .top, endPoint: .bottom)
    }
    static var goldButton: LinearGradient {
        LinearGradient(colors: [mustard, Color(hex: 0xCF8F2C)], startPoint: .top, endPoint: .bottom)
    }
    static var navyBar: LinearGradient {
        LinearGradient(colors: [inkSoft, ink], startPoint: .top, endPoint: .bottom)
    }

    // MARK: Type — high-contrast serif display over a clean sans
    /// Display serif (New York) — screen titles, card titles, big numbers.
    static func title(_ size: CGFloat = 28) -> Font {
        .system(size: size, weight: .semibold, design: .serif)
    }
    /// Section / emphasis heading. Sans so it reads cleanly in buttons & rows.
    static func heading(_ size: CGFloat = 20) -> Font {
        .system(size: size, weight: .semibold, design: .default)
    }
    static func body(_ size: CGFloat = 16) -> Font {
        .system(size: size, weight: .medium, design: .default)
    }
    static func label(_ size: CGFloat = 13) -> Font {
        .system(size: size, weight: .bold, design: .default)
    }
    /// Editorial serif at any weight (e.g. italic accent words).
    static func serif(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    /// Maps a legacy CTA face colour to its Curion equivalent: the old orange
    /// call-to-action becomes solid ink; everything else keeps its colour.
    static func ctaFace(_ c: Color) -> Color { (c == orange || c == teal) ? ink : c }
}

extension Color {
    init(hex: UInt, alpha: Double = 1) {
        self.init(
            .sRGB,
            red:   Double((hex >> 16) & 0xff) / 255,
            green: Double((hex >> 8) & 0xff) / 255,
            blue:  Double(hex & 0xff) / 255,
            opacity: alpha
        )
    }
}

// MARK: - Background wrapper
/// Cream paper with a very faint paper grain.
struct AppBackground<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ZStack {
            CX.appBackground.ignoresSafeArea()
            PaperGrain().ignoresSafeArea().allowsHitTesting(false)
            content
        }
    }
}

/// Alias of `AppBackground` kept for screens that opted into the "warm" look.
struct WarmBackground<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        AppBackground { content }
    }
}

/// A barely-there speckle that makes the flat cream read as printed paper.
struct PaperGrain: View {
    var body: some View {
        Canvas { ctx, size in
            var rng = SeededRandom(seed: 7)
            let n = Int(size.width * size.height / 900)
            for _ in 0..<n {
                let x = rng.next() * size.width, y = rng.next() * size.height
                let r = 0.5 + rng.next() * 0.7
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                         with: .color(CX.ink.opacity(0.035)))
            }
        }
        .drawingGroup()
    }
}

/// Tiny deterministic PRNG so decorative patterns don't shimmer between renders.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((state >> 33) & 0xFFFFFF) / CGFloat(0xFFFFFF)
    }
}

// MARK: - Tone-on-tone card patterns
/// The light background drawings inside Curion's coloured cards — chain rings,
/// graph-paper checks, ripples, hatching, waves, dots, dashes. They're drawn in
/// a tint of the card colour and fade out toward the leading edge.
enum CXPatternKind: CaseIterable { case rings, grid, ripples, hatch, waves, dots, dashes, checks }

struct CXPattern: View {
    var kind: CXPatternKind
    var color: Color = .white
    var opacity: Double = 0.16
    /// Where the pattern is strongest. Fades out toward the opposite edge.
    var fadeFrom: UnitPoint = .trailing

    var body: some View {
        Canvas { ctx, size in
            let c = GraphicsContext.Shading.color(color.opacity(opacity))
            switch kind {
            case .rings:
                let s: CGFloat = 26
                var y: CGFloat = 6
                var row = 0
                while y < size.height + s {
                    var x: CGFloat = row.isMultiple(of: 2) ? 0 : s / 2
                    while x < size.width + s {
                        ctx.stroke(Path(ellipseIn: CGRect(x: x, y: y, width: s * 0.62, height: s * 0.62)),
                                   with: c, lineWidth: 2)
                        var link = Path()
                        link.move(to: CGPoint(x: x + s * 0.62, y: y + s * 0.31))
                        link.addLine(to: CGPoint(x: x + s, y: y + s * 0.31))
                        ctx.stroke(link, with: c, lineWidth: 2)
                        x += s
                    }
                    y += s; row += 1
                }
            case .grid, .checks:
                let s: CGFloat = kind == .grid ? 14 : 18
                var p = Path()
                var x: CGFloat = 0
                while x <= size.width { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)); x += s }
                var y: CGFloat = 0
                while y <= size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)); y += s }
                ctx.stroke(p, with: c, lineWidth: 1)
                if kind == .checks {
                    var yy: CGFloat = 0; var r = 0
                    while yy < size.height {
                        var xx: CGFloat = r.isMultiple(of: 2) ? 0 : s
                        while xx < size.width {
                            ctx.fill(Path(CGRect(x: xx, y: yy, width: s, height: s)),
                                     with: .color(color.opacity(opacity * 0.45)))
                            xx += s * 2
                        }
                        yy += s; r += 1
                    }
                }
            case .ripples:
                let center = CGPoint(x: size.width * 0.86, y: size.height * 0.5)
                var r: CGFloat = 14
                while r < max(size.width, size.height) * 1.1 {
                    ctx.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                               with: c, lineWidth: 2)
                    r += 13
                }
            case .hatch:
                var p = Path()
                var x: CGFloat = -size.height
                while x < size.width {
                    p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x + size.height, y: 0))
                    x += 13
                }
                ctx.stroke(p, with: c, lineWidth: 5)
            case .waves:
                var y: CGFloat = 8
                while y < size.height + 10 {
                    var p = Path()
                    p.move(to: CGPoint(x: 0, y: y))
                    var x: CGFloat = 0
                    while x <= size.width {
                        p.addLine(to: CGPoint(x: x, y: y + sin(x / 11) * 4))
                        x += 3
                    }
                    ctx.stroke(p, with: c, lineWidth: 1.8)
                    y += 12
                }
            case .dots:
                let s: CGFloat = 12
                var y: CGFloat = 4
                while y < size.height {
                    var x: CGFloat = 4
                    while x < size.width {
                        ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 3, height: 3)), with: c)
                        x += s
                    }
                    y += s
                }
            case .dashes:
                var y: CGFloat = 6; var r = 0
                while y < size.height {
                    var x: CGFloat = r.isMultiple(of: 2) ? 0 : 9
                    while x < size.width {
                        ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: 10, height: 2.5), cornerRadius: 1.25), with: c)
                        x += 18
                    }
                    y += 10; r += 1
                }
            }
        }
        .mask(
            LinearGradient(colors: [.black, .black.opacity(0.55), .clear],
                           startPoint: fadeFrom,
                           endPoint: UnitPoint(x: 1 - fadeFrom.x, y: 1 - fadeFrom.y))
        )
        .allowsHitTesting(false)
    }
}

/// A Curion "print card" background: solid colour + tone-on-tone pattern.
struct CXTileBackground: View {
    var color: Color
    var pattern: CXPatternKind
    var corner: CGFloat = 22
    var patternColor: Color = .white
    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(color)
            .overlay(CXPattern(kind: pattern, color: patternColor)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous)))
    }
}

extension View {
    /// Wraps the view in a coloured, patterned Curion card.
    func cxTile(_ color: Color, pattern: CXPatternKind, corner: CGFloat = 22,
                patternColor: Color = .white) -> some View {
        background(CXTileBackground(color: color, pattern: pattern, corner: corner, patternColor: patternColor))
    }

    /// Tiny uppercase tracked label style (e.g. "MONDAY · IT ALL STARTS TODAY").
    func cxKicker(_ color: Color = CX.muted, size: CGFloat = 11) -> some View {
        font(.system(size: size, weight: .bold)).kerning(1.4).foregroundStyle(color)
    }
}

// MARK: - Bauhaus corner shapes
/// The playful geometric cluster (big mustard disc, outlined ring, small tomato
/// dot) that peeks in from a screen corner and drifts very slowly.
struct BauhausCorner: View {
    var size: CGFloat = 220
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            ZStack {
                Circle().fill(CX.mustard)
                    .frame(width: size, height: size)
                    .offset(x: size * 0.38 + CGFloat(sin(t * 0.35)) * 4,
                            y: -size * 0.42 + CGFloat(cos(t * 0.3)) * 4)
                Circle().stroke(CX.blue, lineWidth: 5)
                    .frame(width: size * 0.26, height: size * 0.26)
                    .offset(x: -size * 0.08 + CGFloat(cos(t * 0.5)) * 6,
                            y: size * 0.02 + CGFloat(sin(t * 0.45)) * 5)
                Circle().fill(CX.tomato)
                    .frame(width: size * 0.07, height: size * 0.07)
                    .offset(x: size * 0.02 + CGFloat(sin(t * 0.8)) * 3,
                            y: size * 0.24 + CGFloat(cos(t * 0.7)) * 3)
            }
            .frame(width: size, height: size)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Card tones (colour + pattern sets for list cards)
/// The rotating set of print-card looks used by list cards: steel blue with
/// chain rings, ink with graph grid, tomato with ripples, mustard with
/// hatching, olive with waves.
struct CXTone {
    let fill: Color
    let pattern: CXPatternKind
    let text: Color
    let sub: Color
    /// Colour of the small play/arrow disc that sits on this tone.
    let disc: Color
    let discIcon: Color

    static let all: [CXTone] = [
        CXTone(fill: CX.blue,    pattern: .rings,   text: .white,  sub: .white.opacity(0.86), disc: CX.ink,     discIcon: .white),
        CXTone(fill: CX.ink,     pattern: .grid,    text: CX.cream, sub: CX.cream.opacity(0.74), disc: CX.mustard, discIcon: CX.ink),
        CXTone(fill: CX.tomato,  pattern: .ripples, text: .white,  sub: .white.opacity(0.88), disc: CX.ink,     discIcon: .white),
        CXTone(fill: CX.mustard, pattern: .hatch,   text: CX.ink,  sub: CX.ink.opacity(0.74), disc: CX.ink,     discIcon: .white),
        CXTone(fill: CX.olive,   pattern: .waves,   text: .white,  sub: .white.opacity(0.86), disc: CX.ink,     discIcon: .white),
    ]
    static func at(_ i: Int) -> CXTone { all[((i % all.count) + all.count) % all.count] }
    /// Stable tone for a name (so a card keeps its colour between launches).
    static func index(for name: String) -> Int { name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) } }
    /// Alternating hand-placed tilt, in degrees.
    static func tilt(_ i: Int) -> Double { i.isMultiple(of: 2) ? -0.9 : 0.8 }
}

// MARK: - Entrance motion
/// A soft rise-and-fade the first time a view appears (staggerable).
struct CXEntrance: ViewModifier {
    var delay: Double = 0
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 18)
            .onAppear {
                guard !shown else { return }
                withAnimation(.spring(response: 0.55, dampingFraction: 0.82).delay(delay)) { shown = true }
            }
    }
}
extension View {
    func cxEntrance(delay: Double = 0) -> some View { modifier(CXEntrance(delay: delay)) }
}

/// The white disc that holds a card's illustration (emoji / SF Symbol), with an
/// optional small action disc tucked at its lower-right.
struct CXBadge<Icon: View>: View {
    var size: CGFloat = 64
    var actionIcon: String? = "play.fill"
    var tone: CXTone
    @ViewBuilder var icon: Icon
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            icon
                .frame(width: size, height: size)
                .background(Circle().fill(Color.white))
                .shadow(color: .black.opacity(0.10), radius: 6, y: 3)
            if let actionIcon {
                Image(systemName: actionIcon)
                    .font(.system(size: size * 0.17, weight: .bold))
                    .foregroundStyle(tone.discIcon)
                    .frame(width: size * 0.42, height: size * 0.42)
                    .background(Circle().fill(tone.disc))
                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                    .offset(x: 4, y: 4)
            }
        }
    }
}

// MARK: - Coloured content cards
extension CXTone {
    static var blue: CXTone    { all[0] }
    static var ink: CXTone     { all[1] }
    static var tomato: CXTone  { all[2] }
    static var mustard: CXTone { all[3] }
    static var olive: CXTone   { all[4] }
}

/// A padded, coloured, patterned card — the colourful counterpart of `CXCard`.
/// Content should colour its text with `tone.text` / `tone.sub`.
struct CXToneCard<Content: View>: View {
    var tone: CXTone
    var padding: CGFloat = 18
    var corner: CGFloat = 22
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .cxTile(tone.fill, pattern: tone.pattern, corner: corner)
            .shadow(color: CX.ink.opacity(0.12), radius: 10, y: 5)
    }
}

// MARK: - Tone pastels & deep tints
extension CXTone {
    /// A soft pastel of the tone (blue → powder, ink → lavender, tomato → blush,
    /// mustard → butter, olive → sage).
    var pastel: Color {
        if fill == CX.blue    { return Color(hex: 0xDCE8F2) }
        if fill == CX.tomato  { return Color(hex: 0xF7DDD7) }
        if fill == CX.mustard { return Color(hex: 0xFAEFC8) }
        if fill == CX.olive   { return Color(hex: 0xE2EAD3) }
        return Color(hex: 0xE6DDF1)
    }
    /// The tone as a text/icon colour that reads on paper (mustard is deepened).
    var deep: Color { fill == CX.mustard ? Color(hex: 0xB07A1E) : fill }
}
