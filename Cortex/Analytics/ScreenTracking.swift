import SwiftUI

// =============================================================================
// Per-screen analytics for SwiftUI.
//
// Add `.trackScreen("Home")` to any view and PostHog receives a `$screen` event
// each time that view appears. This is how "each page of the app" is wired up —
// one modifier per page.
// =============================================================================

private struct ScreenTracker: ViewModifier {
    let name: String
    let props: [String: Any]
    func body(content: Content) -> some View {
        content.onAppear { Analytics.screen(name, props) }
    }
}

extension View {
    /// Fire a PostHog `$screen` event when this view appears.
    func trackScreen(_ name: String, _ props: [String: Any] = [:]) -> some View {
        modifier(ScreenTracker(name: name, props: props))
    }
}
