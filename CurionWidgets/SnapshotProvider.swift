import WidgetKit
import SwiftUI

struct SnapshotEntry: TimelineEntry {
    let date: Date
    /// nil = the app hasn't written anything yet (never opened since install).
    let snapshot: CurionWidgetSnapshot?
    var isPreview = false
    /// Curion's in-app Light/Dark setting (nil = unknown → follow the iPhone).
    var appDarkMode: Bool? = CurionWidgetStore.appDarkMode
}

/// One provider for every Curion widget. It only reads what the app last saved;
/// the app asks WidgetKit to reload when that changes. The only timed entries
/// are for Dr. Vix's time-of-day greeting (morning / afternoon / evening /
/// night) over the next day; iOS decides exactly when they show.
struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshot: .preview, isPreview: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        // The widget gallery shows a neutral sample until the app has data.
        if context.isPreview, CurionWidgetStore.read()?.signedIn != true {
            completion(SnapshotEntry(date: .now, snapshot: .preview, isPreview: true))
        } else {
            completion(SnapshotEntry(date: .now, snapshot: CurionWidgetStore.read()))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snapshot = CurionWidgetStore.read()
        let now = Date.now
        let dates = [now] + WGreeting.changes(after: now)
        completion(Timeline(entries: dates.map { SnapshotEntry(date: $0, snapshot: snapshot) },
                            policy: .atEnd))
    }
}

extension CurionWidgetSnapshot {
    /// Gallery/placeholder sample. Generic wording only — no real case or person.
    static let preview = CurionWidgetSnapshot(
        signedIn: true, isPro: true,
        featured: .init(id: "", title: "Your next patient", specialty: "Simulator",
                        difficulty: "Student", locked: false),
        specialties: [
            .init(name: "Cardiology", emoji: "🫀", total: 12, solved: 4, sticker: "spec-cardiology"),
            .init(name: "Neurology", emoji: "🧠", total: 10, solved: 2, sticker: "spec-neurology"),
            .init(name: "Paediatrics", emoji: "👶🏻", total: 9, solved: 1, sticker: "spec-paediatrics"),
            .init(name: "Respiratory", emoji: "🫁", total: 8, solved: 3, sticker: "spec-pulmonology"),
            .init(name: "Endocrinology", emoji: "🧬", total: 7, solved: 0, sticker: "spec-endocrinology"),
            .init(name: "Gastroenterology", emoji: "🩺", total: 7, solved: 2, sticker: "spec-gastroenterology"),
            .init(name: "Nephrology", emoji: "🫘", total: 6, solved: 1, sticker: "spec-nephrology"),
            .init(name: "Psychiatry", emoji: "💭", total: 6, solved: 0, sticker: "spec-psychiatry"),
        ])
}
