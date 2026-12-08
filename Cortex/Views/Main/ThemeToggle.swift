import SwiftUI
import UIKit

/// Me ▸ Dark mode switch.
///
/// Smooth by design: the switch slides on its own first (its feedback goes
/// through `Feedback`, so the Sound / Haptics / Off setting applies), and
/// only then does the app change theme — as ONE cross-fade over the whole
/// screen. Previously the theme flipped mid-slide, so the switch re-rendered
/// half-way through its animation and every colour changed in pieces (the glitch).
struct ThemeToggle: View {
    @AppStorage("darkMode") private var darkMode = false
    /// Drives the switch itself, so its slide is never interrupted.
    @State private var isOn = false
    @State private var pending: Task<Void, Never>?

    var body: some View {
        Toggle("Dark mode", isOn: $isOn.withToggleFeedback())
            .labelsHidden()
            .toggleStyle(CurionSwitchStyle(tint: CX.mustard))
            .onAppear { isOn = darkMode }
            .onChange(of: isOn) { _, on in
                pending?.cancel()
                guard on != darkMode else { return }
                pending = Task { @MainActor in
                    // Let the knob finish sliding before anything repaints.
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled, isOn == on, darkMode != on else { return }
                    ThemeCrossfade.apply { darkMode = on }
                }
            }
            // Keep in step if the theme changes from anywhere else.
            .onChange(of: darkMode) { _, dark in if isOn != dark { isOn = dark } }
            .accessibilityLabel("Dark mode")
    }
}

/// Changes the app theme with a single soft cross-fade: a snapshot of the
/// current screen sits on top, the new theme renders underneath, and the
/// snapshot fades away.
@MainActor
enum ThemeCrossfade {
    static func apply(_ change: @escaping () -> Void) {
        guard let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows)
                .first(where: \.isKeyWindow),
              let snapshot = window.snapshotView(afterScreenUpdates: false) else {
            change()
            return
        }
        snapshot.frame = window.bounds
        snapshot.isUserInteractionEnabled = false
        window.addSubview(snapshot)
        // Swap the theme instantly underneath (no per-view colour animations).
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { change() }
        UIView.animate(withDuration: 0.4, delay: 0.03, options: [.curveEaseInOut, .allowUserInteraction]) {
            snapshot.alpha = 0
        } completion: { _ in
            snapshot.removeFromSuperview()
        }
    }
}
