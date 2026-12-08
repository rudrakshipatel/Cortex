import SwiftUI
import WidgetKit
import UIKit

/// Curion's palette for the widgets: the same values as `CX` in the app
/// (Shared/Theme/Theme.swift), which the extension doesn't compile. Light
/// cream paper; dark mode is deep plum, never black.
enum WTheme {
    static let bg       = dyn(bgLight, bgDark)
    static let bgLight: UInt = 0xF8F0E7
    static let bgDark:  UInt = 0x1A121E
    static let card     = dyn(0xFCF7F1, 0x24172D)
    static let ink      = dyn(0x241A2E, 0xF6ECE1)
    static let muted    = dyn(0x6E6470, 0xB3A7B8)
    static let hairline = dyn(0xE3D7CA, 0x352C38)
    static let cta      = dyn(0x241A2E, 0xF5ECE2)
    static let onCta    = dyn(0xFFFFFF, 0x1A121E)
    static let sand     = dyn(0xF7E6C4, 0x45361F)
    static let tomato   = hex(0xC4432F)
    static let mustard  = hex(0xE3A23E)
    static let blue     = hex(0x33719F)
    static let olive    = hex(0x667A2E)
    static let cream    = hex(0xF8F0E7)
    static let inkFixed = hex(0x241A2E)

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
    static func label(_ size: CGFloat) -> Font { .system(size: size, weight: .bold) }

    static func hex(_ v: UInt) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
              blue: Double(v & 0xFF) / 255)
    }
    private static func uiHex(_ v: UInt) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
    private static func dyn(_ light: UInt, _ dark: UInt) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? uiHex(dark) : uiHex(light) })
    }
}

/// The lowercase "curion" wordmark with its mustard dot, as in the app.
struct WWordmark: View {
    var size: CGFloat = 15
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("cur")
            Text("\u{0131}")
                .overlay(alignment: .top) {
                    Circle().fill(WTheme.mustard)
                        .frame(width: size * 0.2, height: size * 0.2)
                        .offset(y: size * 0.1)
                }
            Text("on")
        }
        .font(WTheme.serif(size))
        .kerning(-size * 0.02)
        .foregroundStyle(WTheme.ink)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Curion")
    }
}

/// Small spaced caps label (e.g. "YOUR PATIENT IS WAITING").
struct WKicker: View {
    let text: String
    var color: Color = WTheme.tomato
    var body: some View {
        Text(text.uppercased())
            .font(WTheme.label(10))
            .kerning(1.1)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

/// The ink pill call-to-action.
struct WPill: View {
    let text: String
    var icon: String? = "arrow.right"
    var body: some View {
        HStack(spacing: 6) {
            Text(text)
            if let icon { Image(systemName: icon) }
        }
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(WTheme.onCta)
        .padding(.horizontal, 12).frame(height: 28)
        .background(WTheme.cta, in: Capsule())
    }
}

extension View {
    /// Show the widget's content in Curion's own Light/Dark appearance
    /// (Me ▸ Dark mode) instead of the iPhone's. Pair with a `CurionScene`
    /// background so the background matches.
    func curionAppearance(_ entry: SnapshotEntry) -> some View {
        modifier(CurionAppearance(dark: entry.appDarkMode))
    }
}

/// Only full-colour Home Screen widgets are re-themed. Lock Screen and tinted /
/// clear Home Screen styles are drawn by iOS from the widget's shapes, and
/// forcing light colours there would make the text unreadable.
private struct CurionAppearance: ViewModifier {
    let dark: Bool?
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    func body(content: Content) -> some View {
        if let dark, renderingMode == .fullColor, !family.isAccessory {
            content.environment(\.colorScheme, dark ? .dark : .light)
        } else {
            content
        }
    }
}

extension WidgetFamily {
    var isAccessory: Bool {
        switch self {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline: return true
        default: return false
        }
    }
}

// MARK: - Dr. Vix scene (the widget background)

/// Dr. Vix standing in front of a coloured disc with two soft rings (the same
/// look as the avatar rings on Home), drawn in the widget BACKGROUND layer:
/// full-bleed, and hidden automatically by iOS in tinted / clear styles so he
/// never shows up as a grey silhouette.
struct VixArt {
    enum Pose: String { case wave = "wvix-wave", idea = "wvix-idea" }
    var pose: Pose
    /// Height Dr. Vix is drawn at; part of him may hang below the widget.
    var height: CGFloat
    /// Disc colour behind him.
    var disc: Color
    var discSize: CGFloat
    /// Distance from the widget's right edge (negative = bleeds off the edge).
    var trailing: CGFloat = 8
    /// How far he hangs below the bottom edge.
    var overhang: CGFloat = 0
}

/// The widget background: Curion paper (in Curion's own Light/Dark on
/// full-colour Home Screen widgets, the iPhone's appearance elsewhere), plus
/// Dr. Vix when `art` is set. iOS draws the container background apart from the
/// content and ignores colour-scheme overrides there, hence fixed colours.
struct CurionScene: View {
    let dark: Bool?
    var art: VixArt? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var isDark: Bool {
        if let dark, renderingMode == .fullColor, !family.isAccessory { return dark }
        return scheme == .dark
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            WTheme.hex(isDark ? WTheme.bgDark : WTheme.bgLight)
            if let art {
                VixFigure(art: art, isDark: isDark).offset(x: -art.trailing, y: art.overhang)
            }
        }
    }
}

/// Dr. Vix in front of his disc and two soft rings.
struct VixFigure: View {
    let art: VixArt
    let isDark: Bool

    var body: some View {
        Image(art.pose.rawValue)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(height: art.height)
            .background(alignment: .top) { rings }
    }

    private var rings: some View {
        let ring = isDark ? Color.white.opacity(0.10) : WTheme.inkFixed.opacity(0.08)
        return ZStack {
            Circle().stroke(ring, lineWidth: 1).frame(width: art.discSize * 1.55, height: art.discSize * 1.55)
            Circle().stroke(ring, lineWidth: 1).frame(width: art.discSize * 1.27, height: art.discSize * 1.27)
            Circle().fill(art.disc.opacity(isDark ? 0.85 : 1)).frame(width: art.discSize, height: art.discSize)
        }
        .frame(width: art.discSize, height: art.discSize)
        .offset(y: art.height * 0.06)
    }
}

/// Dr. Vix filling whatever space is left at the bottom of a widget's content,
/// so he grows or shrinks with the number of rows above him on every iPhone
/// size, and steps aside when there's no real room. Hidden in tinted / clear
/// styles (where he'd be a flat silhouette). Bleeds into the bottom/right
/// margins so he stands on the widget's edge like on the other widgets.
struct WVixFiller: View {
    var pose: VixArt.Pose = .wave
    var minHeight: CGFloat = 50
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { g in
            if renderingMode == .fullColor, g.size.height >= minHeight {
                let margin: CGFloat = 16, overhang: CGFloat = 28
                let h = min(g.size.height + margin + overhang, 196)
                VixFigure(art: VixArt(pose: pose, height: h, disc: WTheme.mustard, discSize: h * 0.59),
                          isDark: scheme == .dark)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .offset(x: 4, y: margin + overhang)
            }
        }
    }
}

// MARK: - Dr. Vix's speech bubble

/// What Dr. Vix is saying: a small card with a tail pointing at him.
struct WBubble: View {
    let text: String
    var tail: BubbleShape.Tail = .trailing
    var size: CGFloat = 11.5

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(WTheme.ink)
            .lineLimit(2)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .padding(tail == .trailing ? .trailing : .bottom, 6)
            .background {
                BubbleShape(tail: tail).fill(WTheme.card)
                    .overlay(BubbleShape(tail: tail).stroke(WTheme.hairline, lineWidth: 1))
            }
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A rounded rectangle with a small tail, as one outline (so the border has no seam).
struct BubbleShape: Shape {
    enum Tail { case trailing, bottomLeading }
    var tail: Tail
    var radius: CGFloat = 11
    var tailSize: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        var r = rect
        if tail == .trailing { r.size.width -= tailSize } else { r.size.height -= tailSize }
        let c = min(radius, r.height / 2, r.width / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + c, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - c, y: r.minY))
        p.addArc(center: CGPoint(x: r.maxX - c, y: r.minY + c), radius: c,
                 startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        if tail == .trailing {
            let mid = r.midY
            p.addLine(to: CGPoint(x: r.maxX, y: mid - tailSize))
            p.addLine(to: CGPoint(x: r.maxX + tailSize, y: mid))
            p.addLine(to: CGPoint(x: r.maxX, y: mid + tailSize))
        }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c))
        p.addArc(center: CGPoint(x: r.maxX - c, y: r.maxY - c), radius: c,
                 startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        if tail == .bottomLeading {
            let x = r.minX + c + 10
            p.addLine(to: CGPoint(x: x + tailSize * 1.4, y: r.maxY))
            p.addLine(to: CGPoint(x: x, y: r.maxY + tailSize))
            p.addLine(to: CGPoint(x: x, y: r.maxY))
        }
        p.addLine(to: CGPoint(x: r.minX + c, y: r.maxY))
        p.addArc(center: CGPoint(x: r.minX + c, y: r.maxY - c), radius: c,
                 startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + c))
        p.addArc(center: CGPoint(x: r.minX + c, y: r.minY + c), radius: c,
                 startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// Dr. Vix's face in a mustard circle (for headers).
struct WVixAvatar: View {
    var size: CGFloat = 30
    var body: some View {
        Image("wvix-head")
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: size, height: size)
            .background(WTheme.mustard)
            .clipShape(Circle())
            .overlay(Circle().stroke(WTheme.hairline, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// Dr. Vix's greeting for the time of day the widget is showing.
enum WGreeting {
    static func line(for date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12:  return "Good morning, Doctor!"
        case 12..<17: return "Good afternoon, Doctor!"
        case 17..<22: return "Good evening, Doctor!"
        default:      return "Up late, Doctor?"
        }
    }

    /// The next times the greeting changes, within a day of `date`.
    static func changes(after date: Date) -> [Date] {
        let cal = Calendar.current
        return [5, 12, 17, 22].compactMap { h in
            cal.nextDate(after: date, matching: DateComponents(hour: h, minute: 0),
                         matchingPolicy: .nextTime)
        }.sorted()
    }
}

/// A specialty's illustrated sticker, as on the Practice tab (emoji fallback).
struct WSticker: View {
    let specialty: CurionWidgetSnapshot.Specialty
    var size: CGFloat = 30

    var body: some View {
        if let name = specialty.sticker.map({ "w" + $0 }), UIImage(named: name) != nil {
            Image(name)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .shadow(color: WTheme.inkFixed.opacity(0.22), radius: 1.5, y: 1.5)
                .rotationEffect(.degrees(Self.tilt(specialty.name)))
                .accessibilityHidden(true)
        } else {
            Text(specialty.emoji).font(.system(size: size * 0.7))
        }
    }

    /// Same stable little tilt the app gives each sticker.
    static func tilt(_ name: String) -> Double {
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return Double(sum % 5 - 2) * 3
    }
}
