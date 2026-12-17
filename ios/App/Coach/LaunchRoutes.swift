import AppIntents
import UIKit

/// Where a widget, nudge, quick action, Siri or a share asks the app to open. The route waits in the App Group
/// until the page takes it (window.ehLaunch, or coach-launch when the page starts).
enum LaunchRoutes {
    static let waiting = Notification.Name("org.examinedhuman.launchRoute")
    static let quickAction = "org.examinedhuman.app.coach"

    /// The routes the page understands, as MainActivity's ROUTE pattern.
    static func valid(_ route: String) -> Bool {
        route.range(of: "\\A(practice|daily(:\\d{4}-\\d{2}-\\d{2})?|coach)\\z", options: .regularExpression) != nil
    }

    static func request(_ route: String) {
        guard valid(route) else { return }
        CoachStore.setLaunchRoute(route)
        NotificationCenter.default.post(name: waiting, object: nil)
    }

    static func open(_ url: URL) {
        guard url.scheme?.lowercased() == "examinedhuman", url.host == "open",
              let route = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "route" })?.value
        else { return }
        request(route)
    }

    @discardableResult
    static func shortcut(_ item: UIApplicationShortcutItem) -> Bool {
        guard item.type == quickAction else { return false }
        request("coach")
        return true
    }
}

/// "Log with coach" for Siri, Spotlight and the Shortcuts app: opens the coach's message box.
struct LogWithCoach: AppIntent {
    static let title: LocalizedStringResource = "Log with coach"
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        LaunchRoutes.request("coach")
        return .result()
    }
}

struct CoachShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LogWithCoach(), phrases: ["Log with \(.applicationName)", "Tell \(.applicationName) what to log"],
                    shortTitle: "Log with coach", systemImageName: "text.bubble")
    }
}
