import XCTest

/// Walks through the app on the iPhone Duo. tests/duo_poses.sh folds it and takes the pictures at each stop.
final class DuoTests: XCTestCase {
    private let app = XCUIApplication()

    private func pose(_ name: String) {
        FileManager.default.createFile(atPath: "/tmp/ask/\(name)", contents: nil)
        for _ in 0..<120 where !FileManager.default.fileExists(atPath: "/tmp/done/\(name)") { sleep(1) }
    }

    func testEveryScreen() throws {
        continueAfterFailure = false
        app.launch()
        let connect = app.buttons["connect"].firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 60), app.debugDescription)
        connect.tap()
        let folder = app.buttons["folder-Vacation"]
        XCTAssertTrue(folder.waitForExistence(timeout: 40), app.debugDescription)
        sleep(3)
        pose("1-pc")

        folder.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Full Access"]
        if allow.waitForExistence(timeout: 20) { allow.tap() }
        let all = app.buttons["selectAll"]
        XCTAssertTrue(all.waitForExistence(timeout: 30), app.debugDescription)
        sleep(2)
        all.tap()
        sleep(2)
        pose("2-photos")

        app.buttons["upload"].tap()
        XCTAssertTrue(app.images["batchDone"].firstMatch.waitForExistence(timeout: 180), app.debugDescription)
        sleep(1)
        pose("3-uploads")
        app.tabBars.buttons["iPhones"].tap()
        sleep(1)
        pose("4-iphones")
        app.tabBars.buttons["Settings"].tap()
        sleep(1)
        pose("5-settings")
    }
}
