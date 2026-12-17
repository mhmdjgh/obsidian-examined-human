import LocalAuthentication
import UIKit
import UniformTypeIdentifiers
import WebKit

/// The app's one screen: the shared mobile UI in an offline WKWebView, and the native pieces it asks for
/// (pickers, Face ID, the key dialog, privacy covers). The iOS counterpart of android/java/MainActivity.java.
final class MainViewController: UIViewController {
    private static let chrome = UIColor(red: 17 / 255, green: 17 / 255, blue: 17 / 255, alpha: 1)
    private let outbox = Outbox()
    private lazy var assets = WebAssets(outbox: outbox)
    private(set) lazy var bridge = Bridge(outbox: outbox)
    private var webView: WKWebView!
    private var bottom: NSLayoutConstraint!
    private let cover = PrivacyCover()
    private var rulesReady = false
    private var pageLoaded = false
    /// The page has opened a database and asked for its launch route (coach-launch), so window.ehLaunch can act.
    private var pageReady = false
    private var locked = DeviceSettings.lock
    private var authenticating = false
    /// Ask for Face ID once each time the locked app comes to the front.
    private var promptWhenActive = DeviceSettings.lock
    /// "light" or "dark", from Settings → Appearance in the page: native dialogs follow it.
    private(set) var theme = "dark"
    private var picker: ((Result<URL, Error>) -> Void)?
    private var offsetWatch: NSKeyValueObservation?

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Self.chrome
        bridge.controller = self

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(assets, forURLScheme: WebAssets.scheme)
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.dataDetectorTypes = []
        configuration.userContentController.add(WeakMessageHandler(bridge), contentWorld: .page, name: "eh")

        let web = WKWebView(frame: .zero, configuration: configuration)
        web.isOpaque = false
        web.backgroundColor = Self.chrome
        web.scrollView.backgroundColor = Self.chrome
        // The page lays itself out edge to edge (viewport-fit=cover) and scrolls its own panels.
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        web.allowsLinkPreview = false
        web.allowsBackForwardNavigationGestures = false
        web.navigationDelegate = self
        web.uiDelegate = self
        web.accessibilityIdentifier = "eh-page"
        #if DEBUG
        web.isInspectable = true
        #endif
        web.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(web)
        bottom = web.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        NSLayoutConstraint.activate([web.topAnchor.constraint(equalTo: view.topAnchor), web.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                                     web.trailingAnchor.constraint(equalTo: view.trailingAnchor), bottom])
        webView = web
        // The document never scrolls (panels do); undo WebKit's own nudges when the keyboard appears.
        offsetWatch = web.scrollView.observe(\.contentOffset, options: [.new]) { scroll, _ in
            if scroll.contentOffset != .zero { scroll.contentOffset = .zero }
        }

        // Swipe from the left edge: the page's own Back (closes a sheet, the sidebar, or returns home).
        let back = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeBack(_:)))
        back.edges = .left
        view.addGestureRecognizer(back)

        cover.translatesAutoresizingMaskIntoConstraints = false
        cover.onUnlock = { [weak self] in self?.unlock() }
        view.addSubview(cover)
        NSLayoutConstraint.activate([cover.topAnchor.constraint(equalTo: view.topAnchor), cover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                                     cover.leadingAnchor.constraint(equalTo: view.leadingAnchor), cover.trailingAnchor.constraint(equalTo: view.trailingAnchor)])

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboard(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboard(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        center.addObserver(self, selector: #selector(captureChanged), name: UIScreen.capturedDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(routeWaiting), name: LaunchRoutes.waiting, object: nil)

        updateCover()
        installOfflineRules()
    }

    // MARK: Page

    /// Belt and braces with the page's Content-Security-Policy: the web view itself cannot reach the network.
    private func installOfflineRules() {
        let rules = """
        [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^wss?://"},"action":{"type":"block"}},
         {"trigger":{"url-filter":"^ftp://"},"action":{"type":"block"}}]
        """
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "eh-offline-1", encodedContentRuleList: rules) { [weak self] list, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                guard let list else {
                    self.cover.show(.failed("Examined Human could not start its offline protection. Restart the app."))
                    return
                }
                self.webView.configuration.userContentController.add(list)
                self.rulesReady = true
                self.loadPageIfNeeded()
            }
        }
    }

    private func loadPageIfNeeded() {
        guard rulesReady, !locked, !pageLoaded else { return }
        pageLoaded = true
        pageReady = false
        #if DEBUG
        if TestHooks.resetWebData {
            TestHooks.resetWebData = false
            WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) { [weak self] in
                self?.webView.load(URLRequest(url: WebAssets.page))
            }
            return
        }
        #endif
        webView.load(URLRequest(url: WebAssets.page))
    }

    /// The page asked for its launch route after opening a database: later routes go straight to it.
    func launchReady() {
        pageReady = true
    }

    /// Native → page: one JSON reply or stream event, delivered in order.
    func post(_ json: String) {
        guard pageLoaded else { return }
        webView.callAsyncJavaScript("window.ehReceive && window.ehReceive(payload)", arguments: ["payload": json], in: nil, in: .page, completionHandler: nil)
    }

    @objc private func routeWaiting() {
        DispatchQueue.main.async { self.deliverPendingRoute() }
    }

    /// A widget, nudge, quick action, Siri or a share left a route: tell the running page, or leave it for coach-launch.
    func deliverPendingRoute() {
        guard pageReady, !locked, let route = CoachStore.takeLaunchRoute() else { return }
        webView.callAsyncJavaScript("window.ehLaunch && window.ehLaunch(route)", arguments: ["route": route], in: nil, in: .page, completionHandler: nil)
    }

    @objc private func edgeBack(_ gesture: UIScreenEdgePanGestureRecognizer) {
        guard gesture.state == .ended, pageLoaded, !locked else { return }
        webView.evaluateJavaScript("window.ehBack && window.ehBack()", completionHandler: nil)
    }

    func setTheme(_ value: String) {
        theme = value == "light" ? "light" : "dark"
    }

    private var interfaceStyle: UIUserInterfaceStyle { theme == "light" ? .light : .dark }

    // MARK: Keyboard

    /// Like Android's adjustResize: the page shrinks above the keyboard, so the focused field stays in view.
    @objc private func keyboard(_ note: Notification) {
        let info = note.userInfo ?? [:]
        var overlap: CGFloat = 0
        if note.name != UIResponder.keyboardWillHideNotification, let end = (info[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue,
           let screen = view.window?.screen {
            let local = view.convert(end, from: screen.coordinateSpace)
            overlap = max(0, view.bounds.maxY - local.minY)
        }
        guard bottom.constant != -overlap else { return }
        bottom.constant = -overlap
        let duration = (info[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        let curve = (info[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 7
        UIView.animate(withDuration: duration, delay: 0, options: UIView.AnimationOptions(rawValue: curve << 16)) {
            self.view.layoutIfNeeded()
        }
    }

    // MARK: Privacy

    private var captured: Bool { view.window?.windowScene?.screen.isCaptured ?? false }

    @objc private func captureChanged() { updateCover() }

    /// Locked: the unlock screen. Hidden from recording while `secure` is on and the screen is captured.
    func updateCover(switcher: Bool = false) {
        if locked { cover.show(.locked) }
        else if DeviceSettings.secure && captured { cover.show(.recording) }
        else if switcher { cover.show(.switcher) }
        else { cover.hide() }
    }

    func willResignActive() {
        // The app switcher shows a snapshot: cover the content when App lock or Hide from screen recording is on.
        if !authenticating && (DeviceSettings.lock || DeviceSettings.secure) { updateCover(switcher: true) }
    }

    func didEnterBackground() {
        if !authenticating && DeviceSettings.lock {
            locked = true
            updateCover()
        }
    }

    func willEnterForeground() {
        promptWhenActive = locked
    }

    func didBecomeActive() {
        Nudges.appOpened()
        if !authenticating { updateCover() }
        if locked && promptWhenActive {
            promptWhenActive = false
            unlock()
        }
        deliverPendingRoute()
    }

    private func unlock() {
        guard locked, !authenticating else { return }
        let context = LAContext()
        var problem: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            cover.show(.noPasscode)
            return
        }
        authenticating = true
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Examined Human") { ok, _ in
            DispatchQueue.main.async {
                self.authenticating = false
                guard ok else { return self.updateCover() }
                self.locked = false
                self.updateCover()
                self.loadPageIfNeeded()
                self.deliverPendingRoute()
            }
        }
    }

    /// Settings → App lock: confirm with Face ID or the passcode, then switch. Answers with the new state.
    func toggleLock(_ done: @escaping (Any?, String?) -> Void) {
        let context = LAContext()
        var problem: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            return done(nil, "Set a passcode in the Settings app first.")
        }
        authenticating = true
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Confirm it’s you to change App lock") { ok, _ in
            DispatchQueue.main.async {
                self.authenticating = false
                if ok { DeviceSettings.lock.toggle() }
                self.updateCover()
                done(DeviceSettings.lock, nil)
            }
        }
    }

    // MARK: Pickers and dialogs

    /// Files: a folder (kept with a bookmark) or a Markdown note (kept for this session only).
    func pick(_ kind: String, done: @escaping (Result<URL, Error>) -> Void) {
        let controller: UIDocumentPickerViewController
        if kind == "folder" {
            controller = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        } else {
            let markdown = UTType(filenameExtension: "md", conformingTo: .text)
            controller = UIDocumentPickerViewController(forOpeningContentTypes: [markdown, .plainText, .text].compactMap { $0 })
        }
        showPicker(controller, done: done)
    }

    /// Save as Markdown → Choose a location: the system's export sheet, with a copy of the note.
    func export(_ file: URL, done: @escaping (Result<URL, Error>) -> Void) {
        let controller = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        showPicker(controller, done: done)
    }

    private func showPicker(_ controller: UIDocumentPickerViewController, done: @escaping (Result<URL, Error>) -> Void) {
        if let previous = picker {
            picker = nil
            previous(.failure(HostError("Selection cancelled.")))
        }
        controller.delegate = self
        controller.allowsMultipleSelection = false
        controller.overrideUserInterfaceStyle = interfaceStyle
        picker = done
        topmost.present(controller, animated: true)
    }

    /// The coach's API key: typed into a native secure field, never seen by the page.
    func askForKey(label: String, host: String, done: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: "\(label) API key",
                                      message: "Kept in this iPhone’s keychain. It is sent only to \(host), never to the app’s pages.",
                                      preferredStyle: .alert)
        alert.overrideUserInterfaceStyle = interfaceStyle
        alert.addTextField { field in
            field.isSecureTextEntry = true
            field.placeholder = "API key"
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.spellCheckingType = .no
            field.smartDashesType = .no
            field.smartQuotesType = .no
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done(nil) })
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak alert] _ in
            let field = alert?.textFields?.first
            let key = field?.text ?? ""
            field?.text = ""
            done(key)
        })
        topmost.present(alert, animated: true)
    }

    private var topmost: UIViewController {
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

extension MainViewController: UIDocumentPickerDelegate {
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let pending = picker else { return }
        picker = nil
        if let url = urls.first { pending(.success(url)) } else { pending(.failure(HostError("Selection cancelled."))) }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard let pending = picker else { return }
        picker = nil
        pending(.failure(HostError("Selection cancelled.")))
    }
}

extension MainViewController: WKNavigationDelegate, WKUIDelegate {
    /// Only the app's own page loads in the main frame; links, forms and redirects go nowhere.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let ownPage = action.request.url == WebAssets.page && action.targetFrame?.isMainFrame == true
            && (action.navigationType == .other || action.navigationType == .reload)
        return ownPage ? .allow : .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The system reclaimed the page's memory: start it again (unsaved drafts live in the database).
        pageLoaded = false
        pageReady = false
        loadPageIfNeeded()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
}

/// WKUserContentController keeps its handlers alive; this keeps the bridge from keeping itself alive.
final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var bridge: Bridge?
    init(_ bridge: Bridge) { self.bridge = bridge }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        bridge?.receive(message)
    }
}
