import UIKit
import UserNotifications

/// Handles APNs device-token registration and routes the token to Supabase so
/// the server can push to this device. Notification taps are handled by
/// NotificationManager (set as the UNUserNotificationCenter delegate here).
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = NotificationManager.shared
        return true
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppOrientation.allowed
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        Task { await SupabaseService.shared.registerDevice(token: token) }
    }

    /// Silent admin broadcasts (rate-us). Forwarded by notification name so this
    /// shared file doesn't depend on player-only code.
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        if let curion = userInfo["curion"] as? [String: Any],
           curion["type"] as? String == "rate_us", let id = curion["id"] as? String {
            NotificationCenter.default.post(name: .curionRateUs, object: nil, userInfo: ["id": id])
            completionHandler(.newData)
        } else {
            completionHandler(.noData)
        }
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // No remote push available (e.g. no entitlement / simulator without push). Safe to ignore.
    }
}

/// iPhone stays upright, iPad turns freely (as in the project settings). Only a
/// full-screen video may turn an iPhone sideways.
@MainActor
enum AppOrientation {
    private static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private(set) static var allowed: UIInterfaceOrientationMask = isPad ? .all : .portrait

    static func sideways(_ on: Bool, in scene: UIWindowScene?) {
        guard !isPad, (allowed != .portrait) != on else { return }
        allowed = on ? .allButUpsideDown : .portrait
        guard let scene else { return }
        scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: on ? .landscapeRight : .portrait)) { _ in }
    }
}

extension Notification.Name {
    /// userInfo["id"] = rate-us broadcast id.
    static let curionRateUs = Notification.Name("curion.rateUs")
}
