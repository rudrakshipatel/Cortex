import SwiftUI

/// Curion brand logo — an editorial serif wordmark whose "i" carries a mustard
/// dot, plus a compact mark (ink squircle, cream serif "C", mustard dot). Built
/// entirely in SwiftUI so it scales crisply at any size.
struct CortexLogo: View {
    enum Layout { case horizontal, stacked, markOnly }

    var layout: Layout = .horizontal
    /// Size of the square mark; the wordmark scales relative to it.
    var size: CGFloat = 64
    var showTagline: Bool = false

    var body: some View {
        switch layout {
        case .markOnly:
            CurionMark(size: size)
        case .horizontal:
            HStack(spacing: size * 0.28) {
                CurionMark(size: size)
                wordmark
            }
        case .stacked:
            VStack(spacing: size * 0.22) {
                wordmark
            }
        }
    }

    // MARK: Wordmark
    private var wordmark: some View {
        VStack(alignment: layout == .stacked ? .center : .leading, spacing: size * 0.10) {
            CurionWordmark(size: size * (layout == .stacked ? 0.78 : 0.56))
            if showTagline {
                CurionTagline(size: size * 0.22)
            }
        }
    }
}

/// Compact square mark: ink squircle, cream serif "C", mustard dot.
struct CurionMark: View {
    var size: CGFloat = 40
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous).fill(CX.ink)
            Text("C")
                .font(.system(size: size * 0.68, weight: .semibold, design: .serif))
                .foregroundStyle(CX.cream)
                .offset(x: -size * 0.03, y: -size * 0.01)
            Circle().fill(CX.mustard)
                .frame(width: size * 0.2, height: size * 0.2)
                .offset(x: size * 0.2, y: -size * 0.02)
        }
        .frame(width: size, height: size)
        .shadow(color: CX.ink.opacity(0.18), radius: size * 0.12, y: size * 0.06)
    }
}

/// "Curion" in the display serif. The tittle of the "i" is drawn separately in
/// mustard (so the launch screen can animate it via `dotOffset`/`dotScale`).
struct CurionWordmark: View {
    var size: CGFloat = 36
    var color: Color = CX.ink
    var dotColor: Color = CX.mustard
    /// Vertical offset of the dot (launch animation drops it into place).
    var dotOffset: CGFloat = 0
    var dotScale: CGSize = CGSize(width: 1, height: 1)
    var dotOpacity: Double = 1

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("Cur")
            Text("\u{0131}")   // dotless ı — the dot is drawn by us
                .overlay(alignment: .top) {
                    Circle().fill(dotColor)
                        .frame(width: size * 0.2, height: size * 0.2)
                        .scaleEffect(x: dotScale.width, y: dotScale.height, anchor: .bottom)
                        .offset(y: size * 0.085 + dotOffset)
                        .opacity(dotOpacity)
                }
            Text("on")
        }
        .font(.system(size: size, weight: .semibold, design: .serif))
        .kerning(-size * 0.02)
        .foregroundStyle(color)
    }
}

/// "Think like a *doctor*" — serif with an italic accent word.
struct CurionTagline: View {
    var size: CGFloat = 15
    var body: some View {
        (Text("Think like a ")
         + Text("doctor").italic().foregroundColor(CX.tomato))
            .font(.system(size: size, weight: .regular, design: .serif))
            .foregroundStyle(CX.muted)
    }
}

#Preview {
    AppBackground {
        VStack(spacing: 40) {
            CortexLogo(layout: .horizontal, size: 64)
            CortexLogo(layout: .stacked, size: 88, showTagline: true)
            CortexLogo(layout: .markOnly, size: 72)
        }
    }
}
