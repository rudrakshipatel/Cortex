import WidgetKit
import SwiftUI

@main
struct CurionWidgetBundle: WidgetBundle {
    var body: some Widget {
        DiscoverCaseWidget()
        LearningModeWidget()
        SpecialtyExplorerWidget()
    }
}

// MARK: - Shared pieces

/// Shown when nobody is signed in, or the app hasn't saved anything yet.
struct WOpenCurion: View {
    @Environment(\.widgetFamily) private var family
    var message = "Open Curion to get started."

    var body: some View {
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text("Curion").font(.headline)
                Text(message).font(.caption).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "stethoscope").font(.system(size: 20, weight: .semibold))
            }
        case .accessoryInline:
            Text("Open Curion")
        default:
            VStack(alignment: .leading, spacing: 8) {
                WWordmark(size: 17)
                Spacer(minLength: 0)
                Text(message)
                    .font(WTheme.serif(family == .systemSmall ? 15 : 18))
                    .foregroundStyle(WTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.trailing, family == .systemSmall ? 34 : 120)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Dr. Vix waving hello: the background for the "open Curion" state.
private func helloArt(_ family: WidgetFamily) -> VixArt? {
    switch family {
    case .systemSmall:  return VixArt(pose: .wave, height: 92, disc: WTheme.mustard, discSize: 58, trailing: -8, overhang: 34)
    case .systemMedium: return VixArt(pose: .wave, height: 168, disc: WTheme.mustard, discSize: 96, trailing: 14, overhang: 34)
    case .systemLarge:  return VixArt(pose: .wave, height: 230, disc: WTheme.mustard, discSize: 130, trailing: 16, overhang: 30)
    default:            return nil
    }
}

// MARK: - 1. Discover a Case

/// Home's "Your patient is waiting" Simulator case.
struct DiscoverCaseWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CurionDiscoverCase", provider: SnapshotProvider()) { entry in
            DiscoverCaseView(entry: entry).curionAppearance(entry)
        }
        .configurationDisplayName("Discover a Case")
        .description("Dr. Vix's next patient for you: the Simulator case from your Home screen.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

struct DiscoverCaseView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    private var featured: CurionWidgetSnapshot.FeaturedCase? {
        guard let s = entry.snapshot, s.signedIn else { return nil }
        return s.featured
    }

    var body: some View {
        Group {
            if let c = featured {
                content(c)
                    .widgetURL(WidgetRoute.simCase(id: c.id).url)
                    .redacted(reason: entry.isPreview ? .placeholder : [])
            } else {
                WOpenCurion(message: entry.snapshot?.signedIn == true
                            ? "Open Curion to meet your next patient." : "Open Curion to get started.")
                    .widgetURL(WidgetRoute.home.url)
            }
        }
        .containerBackground(for: .widget) {
            CurionScene(dark: entry.appDarkMode, art: featured == nil ? helloArt(family) : art)
        }
    }

    private var art: VixArt? {
        switch family {
        case .systemSmall:  return VixArt(pose: .wave, height: 96, disc: WTheme.mustard, discSize: 60, trailing: -10, overhang: 40)
        case .systemMedium: return VixArt(pose: .wave, height: 172, disc: WTheme.mustard, discSize: 100, trailing: 12, overhang: 38)
        default:            return nil
        }
    }

    @ViewBuilder private func content(_ c: CurionWidgetSnapshot.FeaturedCase) -> some View {
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text("Your patient is waiting").font(.caption2.weight(.semibold)).lineLimit(1)
                Text(c.title).font(.headline).lineLimit(2).privacySensitive()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            VStack(alignment: .leading, spacing: 6) {
                WBubble(text: c.locked ? "This one's for Pro, Doctor." : "Your patient is waiting!")
                Text(c.title)
                    .font(WTheme.serif(18)).foregroundStyle(WTheme.ink)
                    .lineLimit(2).minimumScaleFactor(0.8)
                    .privacySensitive()
                    .layoutPriority(1)
                Spacer(minLength: 0)
                WPill(text: "See My Patient", icon: c.locked ? "lock.fill" : "arrow.right")
            }
            .padding(.trailing, 112)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        default: // systemSmall
            VStack(alignment: .leading, spacing: 4) {
                WKicker(text: "New patient")
                Text(c.title)
                    .font(WTheme.serif(15)).foregroundStyle(WTheme.ink)
                    .lineLimit(3).minimumScaleFactor(0.85)
                    .privacySensitive()
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    if c.locked { Image(systemName: "lock.fill").font(.system(size: 10)) }
                    Text(c.locked ? "Pro" : "See patient →")
                }
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(WTheme.ink)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: - 2. Choose Your Learning Mode

struct LearningModeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CurionLearningMode", provider: SnapshotProvider()) { entry in
            LearningModeView(entry: entry).curionAppearance(entry)
        }
        .configurationDisplayName("Choose Your Learning Mode")
        .description("Talk to a patient in the Simulator, or work through Practice cases.")
        .supportedFamilies([.systemMedium])
    }
}

struct LearningModeView: View {
    let entry: SnapshotEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WBubble(text: WGreeting.line(for: entry.date))
            HStack(spacing: 8) {
                Link(destination: WidgetRoute.simulator.url) {
                    tile(icon: "waveform", title: "Simulator", sub: "Talk to a patient",
                         fill: WTheme.mustard, text: WTheme.inkFixed)
                }
                Link(destination: WidgetRoute.practice.url) {
                    tile(icon: "stethoscope", title: "Practice", sub: "Clinical cases",
                         fill: WTheme.tomato, text: WTheme.cream)
                }
            }
        }
        .padding(.trailing, 92)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(WidgetRoute.home.url)
        .containerBackground(for: .widget) {
            CurionScene(dark: entry.appDarkMode,
                        art: VixArt(pose: .idea, height: 168, disc: WTheme.olive.opacity(0.55),
                                    discSize: 88, trailing: -4, overhang: 36))
        }
    }

    private func tile(icon: String, title: String, sub: String, fill: Color, text: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ZStack {
                Circle().fill(WTheme.cream.opacity(0.9))
                Image(systemName: icon).font(.system(size: 13, weight: .bold)).foregroundStyle(WTheme.inkFixed)
            }
            .frame(width: 28, height: 28)
            Spacer(minLength: 0)
            Text(title).font(WTheme.serif(15.5)).foregroundStyle(text).lineLimit(1).minimumScaleFactor(0.8)
            Text(sub).font(.system(size: 10.5, weight: .medium)).foregroundStyle(text.opacity(0.85))
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// MARK: - 3. Specialty Explorer

struct SpecialtyExplorerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "CurionSpecialties", provider: SnapshotProvider()) { entry in
            SpecialtyExplorerView(entry: entry).curionAppearance(entry)
        }
        .configurationDisplayName("Specialty Explorer")
        .description("Open a Simulator case from the specialty you choose.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct SpecialtyExplorerView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    private var specialties: [CurionWidgetSnapshot.Specialty]? {
        guard let s = entry.snapshot, s.signedIn, !s.specialties.isEmpty else { return nil }
        return s.specialties
    }

    var body: some View {
        Group {
            if let all = specialties {
                content(all)
                    .widgetURL(WidgetRoute.simulator.url)
                    .redacted(reason: entry.isPreview ? .placeholder : [])
            } else {
                WOpenCurion(message: entry.snapshot?.signedIn == true
                            ? "Open Curion to load your Simulator cases." : "Open Curion to get started.")
                    .widgetURL(WidgetRoute.simulator.url)
            }
        }
        .containerBackground(for: .widget) {
            CurionScene(dark: entry.appDarkMode, art: specialties == nil ? helloArt(family) : nil)
        }
    }

    /// One tile in the grid: a specialty, or "+N more" when they don't all fit.
    private enum Tile: Identifiable {
        case specialty(CurionWidgetSnapshot.Specialty)
        case more(Int)
        var id: String {
            switch self { case .specialty(let s): return s.name; case .more: return "+more" }
        }
    }

    private func content(_ all: [CurionWidgetSnapshot.Specialty]) -> some View {
        let large = family == .systemLarge
        // A widget can't scroll: show what fits; if there are more, the last
        // tile says "+N more" and opens the Simulator tab with every specialty.
        let capacity = large ? 10 : 4
        let shown: [Tile] = all.count <= capacity
            ? all.map(Tile.specialty)
            : all.prefix(capacity - 1).map(Tile.specialty) + [.more(all.count - (capacity - 1))]
        let rows = stride(from: 0, to: shown.count, by: 2).map { Array(shown[$0..<min($0 + 2, shown.count)]) }
        return VStack(alignment: .leading, spacing: large ? 10 : 7) {
            header(large: large)
            VStack(spacing: large ? 7 : 6) {
                ForEach(rows.indices, id: \.self) { i in
                    HStack(spacing: large ? 7 : 6) {
                        ForEach(rows[i]) { tile in
                            switch tile {
                            case .specialty(let sp):
                                Link(destination: WidgetRoute.simSpecialty(sp.name).url) { chip(sp, large: large) }
                            case .more(let n):
                                Link(destination: WidgetRoute.simulator.url) { moreChip(n, large: large) }
                            }
                        }
                        if rows[i].count == 1 { Color.clear.frame(maxWidth: .infinity) }
                    }
                    // Large: fixed rows, so Dr. Vix below only gets the space that's really free.
                    .frame(height: large ? 44 : nil)
                    .frame(maxHeight: large ? nil : 46)
                }
            }
            // Dr. Vix takes whatever room is left (none once the grid is full).
            if large { WVixFiller() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func header(large: Bool) -> some View {
        if large {
            HStack(alignment: .center, spacing: 10) {
                WVixAvatar(size: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Specialty Explorer").font(WTheme.serif(19)).foregroundStyle(WTheme.ink)
                    WBubble(text: "Pick one. I'll find you a case.", tail: .bottomLeading, size: 11)
                }
                Spacer(minLength: 0)
                WWordmark(size: 14).frame(maxHeight: .infinity, alignment: .top)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(spacing: 8) {
                WVixAvatar(size: 26)
                Text("Specialty Explorer").font(WTheme.serif(16)).foregroundStyle(WTheme.ink)
                Spacer(minLength: 0)
                WWordmark(size: 13)
            }
        }
    }

    private func chip(_ sp: CurionWidgetSnapshot.Specialty, large: Bool) -> some View {
        // Every case in this specialty solved: a soft olive shade and a tick.
        let done = sp.total > 0 && sp.solved >= sp.total
        return HStack(spacing: 8) {
            WSticker(specialty: sp, size: large ? 30 : 26)
            Text(sp.name)
                .font(.system(size: large ? 13.5 : 12.5, weight: .semibold)).foregroundStyle(WTheme.ink)
                .lineLimit(1).minimumScaleFactor(0.62)
            Spacer(minLength: 0)
            if done {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: large ? 13 : 12)).foregroundStyle(WTheme.olive)
            }
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WTheme.card)
                .overlay {
                    if done { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(WTheme.olive.opacity(0.16)) }
                }
        }
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(done ? WTheme.olive.opacity(0.45) : WTheme.hairline, lineWidth: 1))
    }

    private func moreChip(_ n: Int, large: Bool) -> some View {
        HStack(spacing: 6) {
            Text("+\(n) more")
                .font(.system(size: large ? 13.5 : 12.5, weight: .semibold)).foregroundStyle(WTheme.ink)
            Image(systemName: "arrow.right").font(.system(size: 11, weight: .bold)).foregroundStyle(WTheme.ink)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WTheme.sand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
