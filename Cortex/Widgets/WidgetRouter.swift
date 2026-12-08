import Foundation
#if DEBUG
import os
#endif

/// Holds a widget tap until the main tabs are on screen to act on it (a cold
/// launch from a widget arrives before the tabs exist).
@MainActor
final class WidgetRouter: ObservableObject {
    static let shared = WidgetRouter()
    @Published var pending: WidgetRoute?

    #if DEBUG
    private static let log = Logger(subsystem: "com.docriddles.cortex", category: "Widgets")
    #endif
    static func debugLog(_ message: String) {
        #if DEBUG
        log.info("\(message, privacy: .public)")
        #endif
    }
}
