import Foundation
import WidgetKit

/// Builds the widgets' snapshot from data the app already has and asks
/// WidgetKit to redraw — only when something actually changed. iOS decides
/// when the redraw happens; the app makes no promise about timing.
@MainActor
enum WidgetSync {
    static func update(app: AppState, sim: SimulatorStore) {
        guard SupabaseService.shared.isSignedIn else { clear(); return }

        let featured: CurionWidgetSnapshot.FeaturedCase? = {
            guard let id = sim.homeFeaturedId, let c = sim.cases.first(where: { $0.id == id }) else { return nil }
            return .init(id: c.id, title: c.title, specialty: c.specialty,
                         difficulty: c.difficulty.capitalized,
                         locked: !app.isSimCaseUnlocked(isFree: c.isFree))
        }()

        // Simulator cases, bucketed exactly like the Simulator tab (SimCase.specialty).
        var bySpecialty: [String: [SimCase]] = [:]
        for c in sim.cases { bySpecialty[c.specialty, default: []].append(c) }
        let specialties = bySpecialty.keys
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { name -> CurionWidgetSnapshot.Specialty in
                let cases = bySpecialty[name] ?? []
                return .init(name: name, emoji: specialtyEmoji(name), total: cases.count,
                             solved: cases.filter { app.isSimCaseSolved($0.id) }.count,
                             sticker: SpecialtySticker.asset(for: name))
            }

        let snapshot = CurionWidgetSnapshot(signedIn: true, isPro: app.isPro, featured: featured,
                                            specialties: specialties)
        if CurionWidgetStore.write(snapshot) { WidgetCenter.shared.reloadAllTimelines() }
    }

    /// Signed out / account deleted: wipe everything personal from the widgets.
    static func clear() {
        if CurionWidgetStore.write(.signedOut) { WidgetCenter.shared.reloadAllTimelines() }
    }

    /// Curion's in-app Light/Dark setting changed (or the app launched): tell the
    /// widgets, and redraw them only if it actually changed.
    static func updateAppearance(dark: Bool) {
        if CurionWidgetStore.writeAppDarkMode(dark) { WidgetCenter.shared.reloadAllTimelines() }
    }
}
