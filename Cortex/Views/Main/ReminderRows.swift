import SwiftUI
import UIKit

/// Me ▸ Reminder switch + its "Time" row.
///
/// - Switching it on schedules a daily local notification (default 9:00 PM).
/// - First time: iOS asks for permission. If notifications are blocked, the
///   switch stays on and iOS Settings opens on Curion's notification page; when
///   the user comes back, the reminder is scheduled if they allowed it, or the
///   switch slides back off if they didn't.
/// - The Time row slides in under the switch while it's on; changing the time
///   reschedules straight away.
struct ReminderRows: View {
    @AppStorage(NotificationManager.reminderOnKey) private var reminderOn = false
    @AppStorage(NotificationManager.reminderHourKey) private var hour = NotificationManager.defaultReminderHour
    @AppStorage(NotificationManager.reminderMinuteKey) private var minute = 0
    /// Drives the switch, so it reacts instantly while permission is resolved.
    @State private var isOn = false
    @State private var awaitingSettings = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            line("Reminder") {
                Toggle("Reminder", isOn: $isOn.withToggleFeedback())
                    .labelsHidden()
                    .toggleStyle(CurionSwitchStyle(tint: CX.mustard))
            }
            if isOn {
                line("Time") {
                    // Curion's own picker: the system wheels vibrate by themselves,
                    // ignoring the Feedback setting.
                    CurionTimePicker(selection: time, title: "Reminder time")
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: isOn)
        .task {
            await NotificationManager.shared.syncReminderState()
            isOn = reminderOn
        }
        .onChange(of: isOn) { _, on in
            if on { if !reminderOn { enable() } }
            else if reminderOn || awaitingSettings {
                awaitingSettings = false
                NotificationManager.shared.cancelDailyReminder()
            }
        }
        .onChange(of: reminderOn) { _, on in if on != isOn && !awaitingSettings { isOn = on } }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, awaitingSettings else { return }
            awaitingSettings = false
            Task {
                if await NotificationManager.shared.notificationsAllowed() {
                    _ = await NotificationManager.shared.enableReminder(hour: hour, minute: minute)
                } else {
                    isOn = false
                }
            }
        }
    }

    private func enable() {
        Task {
            switch await NotificationManager.shared.enableReminder(hour: hour, minute: minute) {
            case .scheduled: break
            case .declined: isOn = false
            case .deniedInSettings:
                awaitingSettings = true
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    await UIApplication.shared.open(url)
                }
            }
        }
    }

    /// The reminder time as a Date (today at hour:minute) for the picker.
    private var time: Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date() },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                hour = c.hour ?? NotificationManager.defaultReminderHour
                minute = c.minute ?? 0
                if reminderOn {
                    Task { _ = await NotificationManager.shared.enableReminder(hour: hour, minute: minute) }
                }
            })
    }

    /// Same look as the other Me rows: label left, control right, hairline under.
    private func line<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            Text(title).font(CX.heading(17)).foregroundStyle(CX.ink)
            Spacer(minLength: 12)
            trailing()
        }
        .padding(.vertical, 19)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) { Rectangle().fill(CX.divider).frame(height: 1) }
    }
}
