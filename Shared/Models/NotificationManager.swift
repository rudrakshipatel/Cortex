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

    /// Schedule a repeating daily reminder to solve the daily case, fired at the
    /// given local hour:minute. Asks for notification permission first. Replaces
    /// any existing daily reminder so it's safe to call repeatedly.
    func scheduleDailyReminder(hour: Int = 10, minute: Int = 0) {
        requestAuthorization { granted in
            guard granted else { return }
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
        }
    }

    /// Turn off the daily reminder.
    func cancelDailyReminder() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.dailyReminderID])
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
