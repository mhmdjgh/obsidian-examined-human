import XCTest

/// Opens the synthetic demo database (android/tools/demo-database.mjs) in the real app on a simulator and
/// walks the main screens, keeping a screenshot of each. CI passes the database path as EH_TEST_DATABASE.
final class AppUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        let environment = ProcessInfo.processInfo.environment
        app.launchEnvironment["EH_TEST_RESET"] = "1"
        if let database = environment["EH_TEST_DATABASE"], !database.isEmpty { app.launchEnvironment["EH_TEST_DATABASE"] = database }
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["EH_SCREENSHOTS"], !folder.isEmpty {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("ios-\(name).png"))
        }
    }

    /// A page element by its accessible name, whatever its type: WebKit lists most buttons as buttons, but the
    /// sidebar toggle (aria-haspopup="dialog") as a pop-up, which XCTest reports as "Other".
    private func control(_ predicate: NSPredicate) -> XCUIElement {
        app.webViews.descendants(matching: .any).matching(predicate).firstMatch
    }

    private func control(_ label: String) -> XCUIElement {
        control(NSPredicate(format: "label == %@", label))
    }

    /// Taps a page control once it shows up, preferring a button over text with the same name.
    @discardableResult
    private func tap(_ predicate: NSPredicate, timeout: TimeInterval = 10) -> Bool {
        let element = control(predicate)
        guard element.waitForExistence(timeout: timeout) else { return false }
        let button = app.webViews.buttons.matching(predicate).firstMatch
        (button.exists ? button : element).tap()
        return true
    }

    @discardableResult
    private func tap(_ label: String, timeout: TimeInterval = 10) -> Bool {
        tap(NSPredicate(format: "label == %@", label), timeout: timeout)
    }

    private func contains(_ text: String) -> NSPredicate {
        NSPredicate(format: "label CONTAINS %@", text)
    }

    /// Waits for a screen's own content before its screenshot: on a slow simulator a screen can take seconds.
    private func waitFor(_ predicate: NSPredicate, timeout: TimeInterval = 30) {
        _ = control(predicate).waitForExistence(timeout: timeout)
    }

    /// Waits until a page element is gone, such as the sidebar after a tap on one of its entries.
    private func waitUntilGone(_ label: String, timeout: TimeInterval = 30) {
        let element = control(label), deadline = Date().addingTimeInterval(timeout)
        while element.exists && Date() < deadline { usleep(500_000) }
    }

    /// Opens the sidebar and taps one of its entries.
    @discardableResult
    private func openFromSidebar(_ label: String) -> Bool {
        guard tap("Open EH sidebar", timeout: 5) else { return false }
        sleep(1)
        return tap(label, timeout: 5)
    }

    func testDemoDatabaseOpensAndMainScreensRender() throws {
        guard ProcessInfo.processInfo.environment["EH_TEST_DATABASE"] != nil else {
            throw XCTSkip("Set TEST_RUNNER_EH_TEST_DATABASE to a demo database (see ios/README.md).")
        }
        app.launch()
        XCTAssertTrue(control("Open EH sidebar").waitForExistence(timeout: 90), "the page did not open the demo database")
        XCTAssertTrue(control("Validate Day").waitForExistence(timeout: 30), "Daily Assessment did not draw")
        sleep(2)
        shot("daily")

        if tap("Open EH sidebar") {
            waitFor(NSPredicate(format: "label == %@", "All dashboards"))
            sleep(1)
            shot("sidebar")
            if tap("Practice", timeout: 5) {
                // The coach's portrait is labelled "Ask <coach> for another thought".
                waitFor(contains("for another thought"))
                sleep(3)
                shot("practice")
                // The coach types its line; a second look shows where it got to.
                sleep(6)
                shot("practice-later")
            }
        }
        if openFromSidebar("Settings") {
            waitUntilGone("All dashboards")
            waitFor(NSPredicate(format: "label == %@", "Save preferences"))
            sleep(1)
            shot("settings")
            // Day and valuation, with the Birthday field, is further down the page.
            let birthday = control("Birthday (optional)")
            var swipes = 0
            while swipes < 6, !(birthday.exists && birthday.isHittable) {
                app.webViews.firstMatch.swipeUp(velocity: .slow)
                swipes += 1
            }
            sleep(1)
            shot("settings-birthday")
        }
        if openFromSidebar("All dashboards") {
            waitUntilGone("All dashboards")
            waitFor(NSPredicate(format: "label BEGINSWITH %@", "Engagements"))
            sleep(1)
            shot("dashboards")
            if tap(NSPredicate(format: "label BEGINSWITH %@", "Engagements"), timeout: 5) {
                waitFor(contains("Engagement hierarchy"))
                sleep(2)
                shot("engagements")
            }
        }
        // The coach's button is on every screen but Practice.
        if tap(NSPredicate(format: "label BEGINSWITH %@", "A thought from"), timeout: 5) {
            waitFor(NSPredicate(format: "label == %@", "Another thought"), timeout: 20)
            sleep(3)
            shot("coach")
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testStartsOnTheWelcomeScreenWithoutAFolder() throws {
        app.launchEnvironment["EH_TEST_DATABASE"] = nil
        app.launch()
        XCTAssertTrue(control("Choose a folder").waitForExistence(timeout: 60), "the welcome screen did not appear")
        shot("welcome")
    }
}
