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

    private func button(_ label: String) -> XCUIElement {
        app.webViews.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Taps a page button by its accessible name, if it shows up in time.
    @discardableResult
    private func tap(_ label: String, timeout: TimeInterval = 10) -> Bool {
        let element = button(label)
        guard element.waitForExistence(timeout: timeout) else { return false }
        element.tap()
        return true
    }

    func testDemoDatabaseOpensAndMainScreensRender() throws {
        guard ProcessInfo.processInfo.environment["EH_TEST_DATABASE"] != nil else {
            throw XCTSkip("Set TEST_RUNNER_EH_TEST_DATABASE to a demo database (see ios/README.md).")
        }
        app.launch()
        XCTAssertTrue(button("Open EH sidebar").waitForExistence(timeout: 90), "the page did not open the demo database")
        sleep(2)
        shot("daily")

        if tap("Open EH sidebar") {
            sleep(1)
            shot("sidebar")
            if tap("Practice", timeout: 5) {
                sleep(2)
                shot("practice")
            }
        }
        if tap("Open EH sidebar", timeout: 5), tap("Settings", timeout: 5) {
            sleep(1)
            shot("settings")
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testStartsOnTheWelcomeScreenWithoutAFolder() throws {
        app.launchEnvironment["EH_TEST_DATABASE"] = nil
        app.launch()
        XCTAssertTrue(button("Choose a folder").waitForExistence(timeout: 60), "the welcome screen did not appear")
        shot("welcome")
    }
}
