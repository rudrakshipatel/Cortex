import SwiftUI

/// Always-visible capsule at the top of the root view when the build is NOT
/// talking to production: "STAGING" (orange) or "NO BACKEND · staging not
/// configured" (red). Never shown in production; never intercepts touches.
struct EnvironmentBadge: View {
    let environment: BackendEnvironment

    var body: some View {
        if let style {
            Text(style.text)
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .tracking(0.6)
                .foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(Capsule().fill(style.color.opacity(0.92)))
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                .padding(.top, 2)
                .accessibilityLabel(environment.displayName)
        }
    }

    private var style: (text: String, color: Color)? {
        switch environment.kind {
        case .production:   return nil
        case .staging:      return (text: "STAGING", color: .orange)
        case .unconfigured: return (text: "NO BACKEND · staging not configured", color: .red)
        }
    }
}

extension View {
    /// Overlays `EnvironmentBadge` for the current build's backend environment.
    func environmentBadge(_ environment: BackendEnvironment = AppEnvironment.current) -> some View {
        overlay(alignment: .top) {
            EnvironmentBadge(environment: environment)
                .allowsHitTesting(false)
        }
    }
}
