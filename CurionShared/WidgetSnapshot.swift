import Foundation

// Compiled into BOTH the Curion app and the CurionWidgets extension.
//
// The app writes a small, non-sensitive summary of what's already on screen
// in Curion; the widgets only read it. Deliberately excluded: patient names,
// ages, complaints, diagnoses, account email/ids, tokens, keys — anything
// private. Case titles are safe to show: they're written so they never reveal
// the diagnosis.

/// The App Group both targets share. Must match both .entitlements files.
enum CurionAppGroup {
    static let id = "group.com.docriddles.cortex"
}

struct CurionWidgetSnapshot: Codable, Equatable {
    var signedIn: Bool
    var isPro: Bool
    /// Home's "Your patient is waiting" Simulator case.
    var featured: FeaturedCase?
    /// Simulator specialties, alphabetical (same order as the Simulator tab).
    var specialties: [Specialty]

    struct FeaturedCase: Codable, Equatable {
        var id: String
        var title: String
        var specialty: String
        var difficulty: String
        /// True when the player can't open it (free case already used).
        var locked: Bool
    }

    struct Specialty: Codable, Equatable, Identifiable {
        var name: String
        var emoji: String
        var total: Int
        var solved: Int
        /// The specialty's sticker asset (e.g. "spec-cardiology"); nil in
        /// snapshots saved before stickers were added.
        var sticker: String? = nil
        var id: String { name }
    }

    /// What the widgets show when nobody is signed in (also written on sign-out,
    /// so a previous account's data never lingers on the Home Screen).
    static let signedOut = CurionWidgetSnapshot(signedIn: false, isPro: false, featured: nil,
                                                specialties: [])
}

/// Reads / writes the snapshot in the shared App Group container.
enum CurionWidgetStore {
    private static let key = "curion.widget.snapshot.v1"
    private static let darkModeKey = "curion.widget.darkMode.v1"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: CurionAppGroup.id) }

    /// Curion's own Light/Dark setting (Me ▸ Dark mode), so the widgets match the
    /// app rather than the iPhone. nil = the app hasn't said yet (never opened).
    static var appDarkMode: Bool? {
        defaults?.object(forKey: darkModeKey) as? Bool
    }

    /// Returns true if the stored value changed.
    @discardableResult
    static func writeAppDarkMode(_ dark: Bool) -> Bool {
        guard let defaults, appDarkMode != dark else { return false }
        defaults.set(dark, forKey: darkModeKey)
        return true
    }

    static func read() -> CurionWidgetSnapshot? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(CurionWidgetSnapshot.self, from: data)
    }

    /// Returns true if the stored value changed.
    @discardableResult
    static func write(_ snapshot: CurionWidgetSnapshot) -> Bool {
        guard let defaults, read() != snapshot,
              let data = try? JSONEncoder().encode(snapshot) else { return false }
        defaults.set(data, forKey: key)
        return true
    }
}
