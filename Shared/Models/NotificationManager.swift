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

    /// Asks only when the player has never been asked. For a moment the app has
    /// just promised a notification (an own case being written).
    func askIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    /// Bring the saved state in line with reality: picks up a reminder set in
    /// onboarding (before this state was saved), and shows the reminder as off
    /// if notifications were since turned off in iOS Settings.
    @MainActor
    func syncReminderState() async {
        let d = UserDefaults.standard
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests()
        if let req = pending.first(where: { $0.identifier.hasPrefix(Self.dailyReminderID) }),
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

    /// Upbeat reminder lines. One per day, rotating, so the nudge never reads
    /// the same two days running. Never hints at a diagnosis.
    static let reminderLines: [(title: String, body: String)] = [
        ("🚑 Incoming patient!", "A new case just rolled in. Think you can crack it?"),
        ("Dr. Vix saved you a tricky one 🕵️", "One patient, one diagnosis, a few minutes. You in?"),
        ("Plot twist incoming 👀", "Today's patient isn't telling you everything. Time to investigate."),
        ("Your stethoscope misses you 🩺", "A patient is waiting in bay 3. Go say hello."),
        ("Ward round time! 📋", "Grab your coffee, doctor. Today's case is ready."),
        ("🧠 The brain gym is open", "Ten minutes of real clinical reasoning beats an hour of flashcards."),
        ("Bleep bleep! 📟", "You're being paged to a new case. Dr. Vix says it's a good one."),
        ("Future consultant spotted ✨", "Keep the momentum going: one case today, sharper tomorrow."),
        ("The patient will see you now 😄", "Take the history, order the tests, make the call."),
        ("Can you beat yesterday's you? 💪", "A fresh case is ready. Show it who's the doctor."),
        ("Mystery symptoms, party of one 🔍", "Today's patient has a puzzle only you can solve."),
        ("Exam season never sleeps ⏱️", "Practise like it's the real thing. Your next patient is waiting."),
        ("Quick consult? ☕", "Dr. Vix wants a second opinion on today's case."),
        ("Doctor, you're needed! 🚨", "A new patient has arrived. Let's find out what's going on."),
    ]

    /// How many days of reminders are queued ahead (iOS allows 64 pending).
    /// Refreshed on every launch, so active users never run out; someone who
    /// stops opening the app simply stops being nudged after this many days.
    private static let reminderDaysAhead = 45

    private func addReminderRequest(hour: Int, minute: Int) {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { pending in
            let old = pending.map(\.identifier).filter { $0.hasPrefix(Self.dailyReminderID) }
            center.removePendingNotificationRequests(withIdentifiers: old + [Self.dailyReminderID])

            let cal = Calendar.current
            let now = Date()
            for offset in 0..<Self.reminderDaysAhead {
                guard let day = cal.date(byAdding: .day, value: offset, to: now) else { continue }
                var comps = cal.dateComponents([.year, .month, .day], from: day)
                comps.hour = hour
                comps.minute = minute
                guard let fire = cal.date(from: comps), fire > now else { continue }

                // Rotate by day number so the order is stable across reschedules.
                let dayNumber = Int(fire.timeIntervalSince1970 / 86_400)
                let line = Self.reminderLines[dayNumber % Self.reminderLines.count]
                let content = UNMutableNotificationContent()
                content.title = line.title
                content.body = line.body
                content.sound = .default

                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                let id = "\(Self.dailyReminderID).\(comps.year!)-\(comps.month!)-\(comps.day!)"
                center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
            }
        }
        DispatchQueue.main.async {
            let d = UserDefaults.standard
            d.set(true, forKey: Self.reminderOnKey)
            d.set(hour, forKey: Self.reminderHourKey)
            d.set(minute, forKey: Self.reminderMinuteKey)
        }
    }

    /// Called on launch: tops the queue back up to `reminderDaysAhead` days and
    /// moves anyone on the old single repeating reminder to the rotating lines.
    @MainActor
    func refreshReminderIfOn() async {
        await syncReminderState()
        let d = UserDefaults.standard
        guard d.bool(forKey: Self.reminderOnKey), await notificationsAllowed() else { return }
        let hour = d.object(forKey: Self.reminderHourKey) as? Int ?? Self.defaultReminderHour
        addReminderRequest(hour: hour, minute: d.integer(forKey: Self.reminderMinuteKey))
    }

    /// Turn off the daily reminder.
    func cancelDailyReminder() {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { pending in
            let ids = pending.map(\.identifier).filter { $0.hasPrefix(Self.dailyReminderID) }
            center.removePendingNotificationRequests(withIdentifiers: ids + [Self.dailyReminderID])
        }
        DispatchQueue.main.async { UserDefaults.standard.set(false, forKey: Self.reminderOnKey) }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Show the alert even when the app is in the foreground.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    /// Notification tapped. "App updated" broadcasts open Curion in the App Store.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if let curion = info["curion"] as? [String: Any], curion["type"] as? String == "update" {
            DispatchQueue.main.async { UIApplication.shared.open(Self.appStoreURL) }
        }
        // "Your case is ready" (Make Your Own Cases) → My cases. Kept as pending
        // too, for a cold launch where the tabs aren't up yet.
        if let curion = info["curion"] as? [String: Any], curion["type"] as? String == "user_case" {
            DispatchQueue.main.async {
                Self.pendingUserCase = true
                NotificationCenter.default.post(name: .curionUserCaseReady, object: nil)
            }
        }
        completionHandler()
    }

    /// A "Your case is ready" notification was tapped and not handled yet.
    static var pendingUserCase = false

    /// Curion's App Store page (opens the App Store app directly).
    static let appStoreURL = URL(string: "itms-apps://apps.apple.com/app/id6784620799")!
}
