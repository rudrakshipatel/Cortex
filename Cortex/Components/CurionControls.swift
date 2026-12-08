import SwiftUI

// Curion's own switch and time picker.
//
// Why these exist: the system UISwitch and the wheel-style DatePicker play their
// OWN vibration, which the app can't turn off. That bypassed the Feedback setting
// (Off still vibrated; Haptics vibrated twice). These look and behave like the
// system controls but produce no feedback themselves — every tap or tick goes
// through `Feedback`, so Sound / Haptics / Off is always respected.

// MARK: - Switch

/// Drop-in replacement for the default switch:
/// `Toggle("…", isOn: $x.withToggleFeedback()).toggleStyle(CurionSwitchStyle(tint: CX.mustard))`
struct CurionSwitchStyle: ToggleStyle {
    var tint: Color

    func makeBody(configuration: Configuration) -> some View {
        CurionSwitch(isOn: configuration.$isOn, tint: tint)
            // VoiceOver sees a normal switch (label, on/off value, double-tap to flip).
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
            }
    }
}

private struct CurionSwitch: View {
    @Binding var isOn: Bool
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(isOn ? tint : Color(uiColor: .systemFill))
            Circle()
                .fill(.white)
                .shadow(color: .black.opacity(0.16), radius: 2.5, y: 1.5)
                .padding(2)
        }
        .frame(width: 51, height: 31)
        .contentShape(Capsule())
        .onTapGesture {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) { isOn.toggle() }
        }
        .opacity(isEnabled ? 1 : 0.5)
    }
}

// MARK: - Time picker

/// Replacement for `DatePicker(…, displayedComponents: .hourAndMinute)` in its
/// compact style: a time chip that opens a small sheet with quiet wheels. The new
/// time is applied once, when the sheet closes (Done or swipe down), the same as
/// the system picker applies its value.
struct CurionTimePicker: View {
    @Binding var selection: Date
    var title: String = "Time"
    @State private var showing = false

    var body: some View {
        Button {
            Feedback.play(.buttonTapped)
            showing = true
        } label: {
            Text(selection, format: .dateTime.hour().minute())
                .font(.system(size: 17))
                .monospacedDigit()
                .foregroundStyle(CX.ink)
                .padding(.horizontal, 11)
                .frame(height: 34)
                .background(Color(uiColor: .tertiarySystemFill),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(Text(selection, format: .dateTime.hour().minute()))
        .accessibilityHint("Opens a time picker")
        .sheet(isPresented: $showing) {
            TimeWheelSheet(title: title, selection: $selection)
                .presentationDetents([.height(340)])
                .presentationDragIndicator(.visible)
                .presentationBackground(CX.paper)
        }
    }
}

private struct TimeWheelSheet: View {
    let title: String
    @Binding var selection: Date
    @Environment(\.dismiss) private var dismiss

    @State private var hour: Int      // 0–23
    @State private var minute: Int

    init(title: String, selection: Binding<Date>) {
        self.title = title
        _selection = selection
        // Start values are set here (not in onAppear) so each wheel opens
        // already centred on the saved time.
        let c = Calendar.current.dateComponents([.hour, .minute], from: selection.wrappedValue)
        _hour = State(initialValue: c.hour ?? 21)
        _minute = State(initialValue: c.minute ?? 0)
    }

    private let uses12h = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?
        .contains("a") ?? true

    var body: some View {
        VStack(spacing: 18) {
            Text(title).font(CX.heading(17)).foregroundStyle(CX.ink).padding(.top, 22)

            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(uiColor: .tertiarySystemFill))
                    .frame(height: WheelColumn.rowHeight)
                HStack(spacing: 0) {
                    if uses12h {
                        WheelColumn(values: Array(1...12), selection: hour12, label: { "\($0)" })
                        WheelColumn(values: Array(0...59), selection: $minute, label: { String(format: "%02d", $0) })
                        WheelColumn(values: [0, 1], selection: amPm,
                                    label: { $0 == 0 ? Calendar.current.amSymbol : Calendar.current.pmSymbol })
                    } else {
                        WheelColumn(values: Array(0...23), selection: $hour, label: { String(format: "%02d", $0) })
                        WheelColumn(values: Array(0...59), selection: $minute, label: { String(format: "%02d", $0) })
                    }
                }
                .padding(.horizontal, 24)
            }

            Button {
                Feedback.play(.buttonTapped)
                dismiss()
            } label: {
                Text("Done")
                    .font(CX.label(16))
                    .foregroundStyle(CX.onCta)
                    .frame(maxWidth: .infinity).frame(height: 50)
                    .background(CX.cta, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 24)
            Spacer(minLength: 0)
        }
        .onDisappear {
            guard let date = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) else { return }
            let old = Calendar.current.dateComponents([.hour, .minute], from: selection)
            if old.hour != hour || old.minute != minute { selection = date }
        }
    }

    private var hour12: Binding<Int> {
        Binding(get: { hour % 12 == 0 ? 12 : hour % 12 },
                set: { h in hour = (h % 12) + (hour >= 12 ? 12 : 0) })
    }
    private var amPm: Binding<Int> {
        Binding(get: { hour >= 12 ? 1 : 0 },
                set: { p in hour = (hour % 12) + (p == 1 ? 12 : 0) })
    }
}

/// One scrolling wheel. Snaps row by row; each new value gives a gentle tick
/// through `Feedback` (Haptics mode only — silent in Sound and Off).
private struct WheelColumn: View {
    static let rowHeight: CGFloat = 40
    private let visibleRows: CGFloat = 5

    let values: [Int]
    @Binding var selection: Int
    let label: (Int) -> String
    @State private var centered: Int?

    init(values: [Int], selection: Binding<Int>, label: @escaping (Int) -> String) {
        self.values = values
        _selection = selection
        self.label = label
        _centered = State(initialValue: selection.wrappedValue)
    }

    var body: some View {
        let height = Self.rowHeight * visibleRows
        ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {      // ≤ 60 rows: plain stack keeps snapping exact
                ForEach(values, id: \.self) { v in
                    let on = v == (centered ?? selection)
                    Text(label(v))
                        .font(.system(size: 22, weight: on ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(on ? CX.ink : CX.muted)
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.rowHeight)
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation(.snappy) { centered = v } }
                        .id(v)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $centered, anchor: .center)
        .contentMargins(.vertical, (height - Self.rowHeight) / 2, for: .scrollContent)
        // A sheet lays out after appearing, so centre on the saved value then.
        .onAppear { DispatchQueue.main.async { proxy.scrollTo(selection, anchor: .center) } }
        }
        .frame(height: height)
        .mask(LinearGradient(colors: [.clear, .black, .black, .clear],
                             startPoint: .top, endPoint: .bottom))
        .onChange(of: selection) { _, v in if centered != v { centered = v } }
        .onChange(of: centered) { _, v in
            guard let v, v != selection else { return }
            selection = v
            Feedback.wheelTick()
        }
        .accessibilityElement()
        .accessibilityValue(label(selection))
        .accessibilityAdjustableAction { dir in
            guard let i = values.firstIndex(of: selection) else { return }
            switch dir {
            case .increment: if i + 1 < values.count { centered = values[i + 1] }
            case .decrement: if i > 0 { centered = values[i - 1] }
            @unknown default: break
            }
        }
    }
}
