import XCTest

/// Drives the real app against the real receiver, saving a picture of each screen.
final class UploadFlowTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() { continueAfterFailure = false }

    private func shot(_ name: String) throws {
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/shots/\(name).png"))
    }

    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    /// Answers the Photos question the way a person would.
    private func allowPhotos(wait: TimeInterval = 15) {
        let allow = springboard.buttons["Allow Full Access"]
        if allow.waitForExistence(timeout: wait) { allow.tap(); sleep(2) }
    }

    /// The second phone. Runs at the same time as test3, which sends to it.
    func test0Receive() throws {
        app.launchArguments = ["--receive"]
        app.launch()
        allowPhotos(wait: 30)
        let status = app.staticTexts["receiveStatus"]
        let ready = expectation(for: NSPredicate(format: "label == 'Ready to receive'"), evaluatedWith: status)
        wait(for: [ready], timeout: 20)
        try shot("19-receive-ready")
        let allow = app.alerts.buttons["Allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 400), "The other phone never asked")
        try shot("20-allow-phone")
        allow.tap()
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: "/tmp/phone-done") { sleep(2) }
        sleep(4)
        try shot("24-receive-done")
        XCTAssertTrue(status.label.hasSuffix("saved"), status.label)
    }

    func test1UploadFromApp() throws {
        app.launch()
        // The first connection: tap Connect, then the PC allows it a few seconds later.
        let connect = app.buttons["connect"].firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout: 30), app.debugDescription)
        try shot("01-found-pc")
        connect.tap()
        XCTAssertTrue(app.staticTexts["code"].waitForExistence(timeout: 5))
        try shot("02-waiting-for-allow")
        let tile = app.buttons["folder-Vacation"]
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "Folders never loaded")
        try shot("1-folders")

        tile.tap()
        let add = app.buttons["addMedia"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        sleep(1)
        try shot("2-folder")

        add.tap()
        allowPhotos()
        let all = app.buttons["selectAll"]
        XCTAssertTrue(all.waitForExistence(timeout: 20))
        sleep(2)
        all.tap()
        sleep(3)
        try shot("3-picker")

        app.buttons["upload"].tap()
        XCTAssertTrue(app.navigationBars["Uploads"].waitForExistence(timeout: 20))
        try shot("4-uploading")
        XCTAssertTrue(app.images["batchDone"].waitForExistence(timeout: 180), "Upload never finished")
        sleep(1)
        try shot("5-finished")

        app.tabBars.buttons["Settings"].tap()
        sleep(1)
        try shot("6-settings")
    }

    /// Sends to the phone that test0 is running on.
    func test3SendToAnotherPhone() throws {
        app.launch()
        app.tabBars.buttons["iPhones"].tap()
        let phone = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'phone-'")).firstMatch
        XCTAssertTrue(phone.waitForExistence(timeout: 300), app.debugDescription)
        try shot("20-phones")
        phone.tap()
        XCTAssertTrue(app.staticTexts["code"].waitForExistence(timeout: 10), app.debugDescription)
        try shot("20-phone-asking")
        let all = app.buttons["selectAll"]
        XCTAssertTrue(all.waitForExistence(timeout: 60))
        sleep(2)
        all.tap()
        sleep(2)
        try shot("21-phone-picker")
        app.buttons["upload"].tap()
        XCTAssertTrue(app.navigationBars["Uploads"].waitForExistence(timeout: 20))
        try shot("22-phone-sending")
        // The PC upload from the first test is still listed, so wait until nothing is in progress.
        let pause = app.buttons["Pause"]
        let idle = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: pause)
        wait(for: [idle], timeout: 180)
        XCTAssertEqual(app.images["batchDone"].firstMatch.label, "All sent and checked")
        sleep(1)
        try shot("23-phone-done")
    }

    /// One new photo has been added since the first test, so exactly that one should go.
    func test4Shortcut() throws {
        let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
        shortcuts.launch()
        sleep(4)
        for label in ["Continue", "Not Now", "Get Started"] where shortcuts.buttons[label].exists { shortcuts.buttons[label].tap(); sleep(1) }
        try shot("30-shortcuts")
        let named = NSPredicate(format: "label CONTAINS 'Send New Photos'")
        if !shortcuts.descendants(matching: .any).matching(named).firstMatch.exists, shortcuts.staticTexts["PC Upload"].firstMatch.exists {
            shortcuts.staticTexts["PC Upload"].firstMatch.tap()
            sleep(2)
        }
        let action = shortcuts.descendants(matching: .any).matching(named).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 15), shortcuts.debugDescription)
        action.tap()
        sleep(6)
        try shot("31-shortcut-asks")
        let inPrompt = [springboard, shortcuts, app].compactMap { host -> XCUIElement? in
            let work = host.descendants(matching: .any).matching(NSPredicate(format: "label == 'Work'")).firstMatch
            return work.exists ? work : nil
        }.first
        guard let work = inPrompt else { return XCTFail("The folder list never appeared\n" + springboard.debugDescription) }
        work.tap()
        sleep(12)
        try shot("32-shortcut-sent")
    }

    func test2ShareFromPhotos() throws {
        let photos = XCUIApplication(bundleIdentifier: "com.apple.mobileslideshow")
        photos.launch()
        sleep(5)
        try? shot("7-photos")
        for label in ["Continue", "Not Now", "Get Started"] where photos.buttons[label].exists { photos.buttons[label].tap(); sleep(1) }
        if springboard.alerts.buttons["Don’t Allow"].waitForExistence(timeout: 5) { springboard.alerts.buttons["Don’t Allow"].tap(); sleep(1) }
        let pictures = photos.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo'"))
        XCTAssertTrue(pictures.firstMatch.waitForExistence(timeout: 15), photos.debugDescription)
        // Some of the grid sits off screen or under the toolbars.
        let middle = pictures.allElementsBoundByIndex.first { (250...600).contains($0.frame.midY) }
        try XCTUnwrap(middle, photos.debugDescription).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(2)
        let share = photos.buttons["Share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 10), photos.debugDescription)
        share.tap()
        sleep(3)
        try shot("8-share-menu")
        let ours = photos.cells["PC Upload"].firstMatch
        XCTAssertTrue(ours.waitForExistence(timeout: 10), photos.debugDescription)
        ours.tap()
        // Without a shared app group the share sheet counts as its own device and asks once more.
        let connect = photos.buttons["connect"].firstMatch
        if connect.waitForExistence(timeout: 10) { connect.tap() }
        let family = photos.staticTexts["Family"].firstMatch
        XCTAssertTrue(family.waitForExistence(timeout: 30), photos.debugDescription)
        family.tap()
        sleep(1)
        try shot("9-share-folders")
        photos.buttons["Send to Family"].tap()
        XCTAssertTrue(photos.staticTexts["1 sent to Family"].waitForExistence(timeout: 60), photos.debugDescription)
        try shot("10-share-done")
    }
}
