import Photos
import XCTest

/// Walks through the app on the iPhone Duo. tests/duo_poses.sh folds it and takes the pictures at each stop.
final class DuoTests: XCTestCase {
    private let app = XCUIApplication()

    private func pose(_ name: String) {
        FileManager.default.createFile(atPath: "/tmp/ask/\(name)", contents: nil)
        for _ in 0..<120 where !FileManager.default.fileExists(atPath: "/tmp/done/\(name)") { sleep(1) }
    }

    /// Adds text to a photo the way the Photos app stores it.
    private func addCaption() throws -> String {
        guard #available(iOS 27, *) else { throw XCTSkip("Needs iOS 27") }
        let answered = expectation(description: "Photos access")
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in answered.fulfill() }
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Full Access"]
        if allow.waitForExistence(timeout: 20) { allow.tap() }
        wait(for: [answered], timeout: 30)
        let caption = "\u{5D9}\u{5D5}\u{5DD} \u{5D4}\u{5D5}\u{5DC}\u{5D3}\u{5EA} \u{1F382} at the beach"
        let photo = try XCTUnwrap(PHAsset.fetchAssets(with: .image, options: nil).firstObject)
        try PHPhotoLibrary.shared().performChangesAndWait {
            let change = PHAssetChangeRequest(for: photo)
            change.caption = caption
            change.addKeyword("birthday")
            change.rating = .five
            change.isFavorite = true
        }
        let again = try XCTUnwrap(PHAsset.fetchAssets(withLocalIdentifiers: [photo.localIdentifier], options: nil).firstObject)
        XCTAssertEqual(again.extendedMetadata.caption, caption)
        return caption
    }

    /// The simulator can read the Mac's disk, so this looks at what the "PC" really saved.
    private func checkCaption(_ caption: String) {
        continueAfterFailure = true
        defer { continueAfterFailure = false }
        let folder = URL(fileURLWithPath: "/tmp/pc/Vacation")
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "xmp" }
        XCTAssertTrue(files.contains { $0.lastPathComponent.precomposedStringWithCanonicalMapping.contains(" (\(caption)).") }, "\(files.map(\.lastPathComponent))")
        let texts = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        XCTAssertEqual(texts.filter { $0.contains(caption) && $0.contains("birthday") && $0.contains("<xmp:Rating>5<") && $0.contains("Favorite>True<") }.count, 1,
                       "Found \(files.count) details files")
    }

    /// On the Duo the tabs sit at the side of the screen and aren't a "tab bar" to the test.
    private func openTab(_ name: String) {
        let tab = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 20), app.debugDescription)
        tab.tap()
    }

    func testEveryScreen() throws {
        continueAfterFailure = false
        let caption = try addCaption()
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
        checkCaption(caption)
        pose("3-uploads")
        openTab("iPhones")
        sleep(1)
        pose("4-iphones")
        openTab("Settings")
        sleep(1)
        pose("5-settings")
    }
}
