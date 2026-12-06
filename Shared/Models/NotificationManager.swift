import SwiftUI
import UserNotifications

/// Schedules the local daily-case reminder. Set as the UNUserNotificationCenter
/// delegate at launch.
final class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()
    private override init() { super.init() }

    func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                DispatchQueue.main.async { completion(granted) }
            }
    }

    // MARK: Daily case reminder
    private static let dailyReminderID = "cx.dailyCaseReminder"

    // Persisted reminder state (Me ▸ Reminder). Onboarding writes it too.
    static let reminderOnKey = "cx.reminderOn"
    static let reminderHourKey = "cx.reminderHour"
    static let reminderMinuteKey = "cx.reminderMinute"
    /// Default reminder time when the user first switches it on: 9:00 PM.
    static let defaultReminderHour = 21

    enum EnableResult { case scheduled, declined, deniedInSettings }

    /// Schedule a repeating daily reminder to solve the daily case, fired at the
    /// given local hour:minute. Asks for notification permission first. Replaces
    /// any existing daily reminder so it's safe to call repeatedly.
    func scheduleDailyReminder(hour: Int = 10, minute: Int = 0) {
        requestAuthorization { [weak self] granted in
            guard granted else { return }
            self?.addReminderRequest(hour: hour, minute: minute)
        }
    }

    /// Me ▸ Reminder switched on. Schedules straight away if notifications are
    /// allowed, asks the first time, and reports `.deniedInSettings` when the
    /// user has blocked them (the caller then sends them to iOS Settings).
    @MainActor
    func enableReminder(hour: Int, minute: Int) async -> EnableResult {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            addReminderRequest(hour: hour, minute: minute)
            return .scheduled
        case .notDetermined:
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            if granted { addReminderRequest(hour: hour, minute: minute); return .scheduled }
            return .declined
        default:
            return .deniedInSettings
        }
    }

    /// Whether the app may currently post notifications.
    func notificationsAllowed() async -> Bool {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    /// Bring the saved state in line with reality: picks up a reminder set in
    /// onboarding (before this state was saved), and shows the reminder as off
    /// if notifications were since turned off in iOS Settings.
    @MainActor
    func syncReminderState() async {
        let d = UserDefaults.standard
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        if let req = pending.first(where: { $0.identifier == Self.dailyReminderID }),
           let trig = req.trigger as? UNCalendarNotificationTrigger,
           let h = trig.dateComponents.hour {
            d.set(true, forKey: Self.reminderOnKey)
            d.set(h, forKey: Self.reminderHourKey)
            d.set(trig.dateComponents.minute ?? 0, forKey: Self.reminderMinuteKey)
        }
        if d.bool(forKey: Self.reminderOnKey), !(await notificationsAllowed()) {
            d.set(false, forKey: Self.reminderOnKey)
        }
    }

    private func addReminderRequest(hour: Int, minute: Int) {
        let content = UNMutableNotificationContent()
        content.title = "Your patient is waiting 🩺"
        content.body = "Solve today's case and stay sharp."
        content.sound = .default

        var comps = DateComponents()
        comps.hour = hour
        comps.minute = minute
        // hour/minute only + repeats → fires once a day at that LOCAL time.
        let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
        let request = UNNotificationRequest(identifier: Self.dailyReminderID, content: content, trigger: trigger)

        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.dailyReminderID])
        center.add(request)
        DispatchQueue.main.async {
            let d = UserDefaults.standard
            d.set(true, forKey: Self.reminderOnKey)
            d.set(hour, forKey: Self.reminderHourKey)
            d.set(minute, forKey: Self.reminderMinuteKey)
        }
    }

    /// Turn off the daily reminder.
    func cancelDailyReminder() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.dailyReminderID])
        DispatchQueue.main.async { UserDefaults.standard.set(false, forKey: Self.reminderOnKey) }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Show the alert even when the app is in the foreground.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}
