import UIKit
import UserNotifications

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        #if DEBUG
        TestHooks.prepare()
        #endif
        UNUserNotificationCenter.current().delegate = NudgeResponses.shared
        Nudges.registerCategories()
        Nudges.registerBackground()
        // Time zone or clock changes, and midnight: plan nudges again and roll the widgets over.
        NotificationCenter.default.addObserver(forName: UIApplication.significantTimeChangeNotification, object: nil, queue: nil) { _ in
            DispatchQueue.global(qos: .utility).async {
                Nudges.reschedule()
                CoachHost.refreshWidgets()
            }
        }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Default", sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

/// Taps on nudges: "Open" (or the nudge itself) opens its route; "Not now" answers it without opening the app.
final class NudgeResponses: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NudgeResponses()

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.actionIdentifier == "later" {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    Nudges.dismissed()
                    done.resume()
                }
            }
            return
        }
        if let route = response.notification.request.content.userInfo["route"] as? String {
            LaunchRoutes.request(route)
        }
        Nudges.appOpened()
    }
}
