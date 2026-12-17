import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var main: MainViewController? { window?.rootViewController as? MainViewController }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.backgroundColor = .black
        window.rootViewController = MainViewController()
        window.makeKeyAndVisible()
        self.window = window
        for context in options.urlContexts { LaunchRoutes.open(context.url) }
        if let item = options.shortcutItem { LaunchRoutes.shortcut(item) }
    }

    /// Widget taps: examinedhuman://open?route=…
    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        for context in contexts { LaunchRoutes.open(context.url) }
    }

    /// Home Screen quick action: Log with coach.
    func windowScene(_ scene: UIWindowScene, performActionFor item: UIApplicationShortcutItem) async -> Bool {
        LaunchRoutes.shortcut(item)
    }

    func sceneWillResignActive(_ scene: UIScene) { main?.willResignActive() }
    func sceneDidEnterBackground(_ scene: UIScene) { main?.didEnterBackground() }
    func sceneWillEnterForeground(_ scene: UIScene) { main?.willEnterForeground() }
    func sceneDidBecomeActive(_ scene: UIScene) { main?.didBecomeActive() }
}
