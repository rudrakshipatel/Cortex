import SwiftUI

// Small building blocks shared by the ASO Intelligence screens. They use the
// Curion design tokens (CX) so the feature reads as part of the admin app.

/// "#4" in ink, "Not in top 200" muted, "—" when never checked.
struct ASOPositionText: View {
    let status: ASOStatus?
    let position: Int?
    var short = false
    var size: CGFloat = 17

    var body: some View {
        Text(ASOFormat.position(status, position, short: short))
            .font(status == .ranked ? .system(size: size, weight: .bold, design: .rounded).monospacedDigit()
                                    : .system(size: max(11, size - 4), weight: .semibold))
            .foregroundStyle(status == .ranked ? CX.ink : CX.muted)
    }
}

/// ▲3 / ▼2 / = / New / Dropped. Up is good (a smaller position number).
struct ASOChangeBadge: View {
    let movement: ASOMovement
    var compact = false

    private var spec: (text: String, icon: String?, color: Color)? {
        switch movement {
        case .up(let n):   return ("\(n)", "arrow.up", CX.olive)
        case .down(let n): return ("\(n)", "arrow.down", CX.tomato)
        case .same:        return (compact ? "=" : "No change", nil, CX.slate)
        case .entered:     return ("Entered", "arrow.up.right", CX.olive)
        case .dropped:     return ("Dropped", "arrow.down.right", CX.tomato)
        case .firstCheck:  return ("First check", nil, CX.blue)
        case .noData:      return nil
        }
    }

    var body: some View {
        if let s = spec {
            HStack(spacing: 2) {
                if let icon = s.icon { Image(systemName: icon).font(.system(size: 10, weight: .heavy)) }
                Text(s.text).font(.system(size: 12, weight: .bold)).monospacedDigit()
            }
            .padding(.horizontal, 7).padding(.vertical, 3)
            .foregroundStyle(s.color)
            .background(s.color.opacity(0.12), in: Capsule())
            .accessibilityLabel(accessibility)
        } else {
            Text("—").font(.system(size: 12, weight: .semibold)).foregroundStyle(CX.muted)
        }
    }

    private var accessibility: String {
        switch movement {
        case .up(let n): return "Up \(n)"
        case .down(let n): return "Down \(n)"
        case .same: return "No change"
        case .entered: return "Entered top 200"
        case .dropped: return "Dropped out of top 200"
        case .firstCheck: return "First check"
        case .noData: return "No data"
        }
    }
}

/// A KPI tile for the overview grid.
struct ASOStatTile: View {
    let title: String
    let value: String
    var caption: String? = nil
    var icon: String
    var tint: Color

    var body: some View {
        CXCard(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: icon).font(.system(size: 13, weight: .bold)).foregroundStyle(tint)
                    Text(title).font(CX.label(12)).foregroundStyle(CX.muted).lineLimit(1).minimumScaleFactor(0.8)
                }
                Text(value).font(CX.title(30)).foregroundStyle(CX.ink).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                if let caption {
                    Text(caption).font(.system(size: 11, weight: .medium)).foregroundStyle(CX.muted).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Country chip, e.g. "🇬🇧 GB".
struct ASOCountryTag: View {
    let code: String
    var body: some View {
        Text("\(ASOFormat.flag(code)) \(code.uppercased())")
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(CX.ink)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(CX.sandLight, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// App icon from an Apple artwork URL with a neutral placeholder.
struct ASOAppIcon: View {
    let url: String?
    var size: CGFloat = 36
    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:))) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            Image(systemName: "app.fill").resizable().scaledToFit().padding(size * 0.2).foregroundStyle(CX.hairline)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous).stroke(CX.hairline, lineWidth: 0.5))
    }
}

/// Banner for the refresh progress / result.
struct ASORefreshBanner: View {
    @ObservedObject var aso: ASOService
    var body: some View {
        switch aso.refresh {
        case .idle: EmptyView()
        case .running(let done, let remaining):
            banner(icon: nil, color: CX.blue,
                   text: remaining.map { "Checking App Store results… \(done) done, \($0) to go" }
                         ?? "Asking the backend to check App Store results…")
        case .finished(let msg): banner(icon: "checkmark.circle.fill", color: CX.olive, text: msg)
        case .failed(let msg):   banner(icon: "exclamationmark.triangle.fill", color: CX.tomato, text: msg)
        }
    }

    private func banner(icon: String?, color: Color, text: String) -> some View {
        HStack(spacing: 10) {
            if let icon { Image(systemName: icon).foregroundStyle(color) } else { ProgressView().tint(color) }
            Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(CX.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !aso.isRefreshing {
                Button { aso.clearRefreshMessage() } label: { Image(systemName: "xmark").font(.caption.bold()) }
                    .foregroundStyle(CX.muted).accessibilityLabel("Dismiss")
            }
        }
        .padding(12)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// The honest-data footnote shown on every ASO screen.
struct ASODisclaimer: View {
    var body: some View {
        Text("Positions are Curion's place (by App Store ID) in Apple's iTunes Search API results — top 200, checked daily. A useful proxy, not a guaranteed live App Store ranking. Apple publishes no search-volume data, so none is shown.")
            .font(.system(size: 11, weight: .medium)).foregroundStyle(CX.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
