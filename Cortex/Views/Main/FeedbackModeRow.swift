import SwiftUI

/// Me ▸ Haptics: Vibration / Off. (Sound is disabled for now — see FeedbackMode.)
///
/// Writes the single stored preference (`FeedbackMode.storageKey`) that
/// `Feedback` reads, so there is exactly one source of truth. Picking a mode
/// gives a tiny preview of it (a click in Sound, a tap in Haptics, nothing
/// in Off).
struct FeedbackModeRow: View {
    @AppStorage(FeedbackMode.storageKey) private var stored = FeedbackMode.defaultMode.rawValue
    @Namespace private var pill

    private var mode: FeedbackMode { FeedbackMode(rawValue: stored) ?? FeedbackMode.defaultMode }

    var body: some View {
        HStack(spacing: 12) {
            Text("Haptics").font(CX.heading(17)).foregroundStyle(CX.ink)
            Spacer(minLength: 12)
            HStack(spacing: 2) {
                ForEach(FeedbackMode.allCases) { option in
                    segment(option)
                }
            }
            .padding(3)
            .overlay(Capsule().stroke(CX.ink, lineWidth: 2))
        }
        .padding(.vertical, 19)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(CX.divider).frame(height: 1) }
    }

    private func segment(_ option: FeedbackMode) -> some View {
        let on = option == mode
        return Button { select(option) } label: {
            Text(option.label)
                .font(CX.label(13.5))
                .foregroundStyle(on ? CX.onCta : CX.ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background {
                    if on {
                        Capsule().fill(CX.cta).matchedGeometryEffect(id: "feedbackPill", in: pill)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Haptics: \(option.label)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func select(_ option: FeedbackMode) {
        guard option != mode else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) { stored = option.rawValue }
        Feedback.play(.buttonTapped)   // played in the NEW mode, as a preview
    }
}
