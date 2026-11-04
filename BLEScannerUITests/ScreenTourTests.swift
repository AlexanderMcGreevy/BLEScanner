import XCTest

/// A smoke test that walks through every screen with the pretend devices
/// (the Simulator has no Bluetooth) and saves a screenshot of each.
///
/// Screenshots are attached to the test result. To also write them as PNG
/// files, run with `TEST_RUNNER_SCREENSHOT_DIR=/some/folder xcodebuild test ...`.
@MainActor
final class ScreenTourTests: XCTestCase {
    private var app: XCUIApplication!
    private var shotNumber = 0

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-inMemoryStore", "-fakeScanner"]
        app.launch()
    }

    func testTourEveryScreen() throws {
        XCTAssertTrue(app.staticTexts["JBL Flip 5"].waitForExistence(timeout: 10), "Nearby list should fill with pretend devices")
        sleep(2)
        snap("nearby")

        // Detail screen for the speaker.
        app.staticTexts["JBL Flip 5"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["JBL Flip 5"].waitForExistence(timeout: 10))
        sleep(3)
        snap("detail-top")
        for page in 1...7 {
            app.swipeUp()
            snap("detail-\(page)")
        }

        // Connect (behind a confirmation) and explore.
        let list = app.collectionViews.firstMatch
        for _ in 0..<8 where !app.buttons["Connect and explore…"].isHittable { list.swipeDown() }
        app.buttons["Connect and explore…"].tap()
        XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 5), "Connecting needs a confirmation")
        snap("connect-confirmation")
        app.buttons["Connect"].tap()
        XCTAssertTrue(app.buttons["Read everything again"].waitForExistence(timeout: 15), "Should connect")
        sleep(2)
        snap("gatt-top")
        app.swipeUp()
        snap("gatt-2")
        app.navigationBars.buttons.firstMatch.tap()

        // The heart-rate strap streams notifications.
        app.navigationBars.buttons.firstMatch.tap()
        app.staticTexts["HRM-Pro:123456"].firstMatch.tap()
        for _ in 0..<8 where !app.buttons["Connect and explore…"].isHittable { list.swipeUp() }
        app.buttons["Connect and explore…"].tap()
        XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 5))
        app.buttons["Connect"].tap()
        XCTAssertTrue(app.buttons["Subscribe"].waitForExistence(timeout: 10))
        app.buttons["Subscribe"].firstMatch.tap()
        sleep(4)
        snap("gatt-notify")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Log ('")).firstMatch.tap()
        sleep(1)
        snap("value-log")
        app.buttons["Done"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()

        app.tabBars.buttons["Profiles"].tap()
        sleep(2)
        snap("profiles")
        app.tabBars.buttons["Settings"].tap()
        sleep(1)
        snap("settings")
        app.swipeUp()
        snap("settings-2")
    }

    /// Look-alike grouping, the help sheet, the finder, and a phone changing its address.
    func testNearbyGroupingFinderAndAddressChange() throws {
        XCTAssertTrue(app.staticTexts["HRM-Pro:123456"].waitForExistence(timeout: 10))
        sleep(3)
        snap("nearby-closest-first")

        let group = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '3 × '")).firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 5), "Three nameless phones should be grouped")
        group.tap()
        sleep(1)
        snap("nearby-group-open")

        app.buttons["Why devices come and go"].tap()
        sleep(1)
        snap("nearby-help")
        app.buttons["Done"].tap()

        // The finder, opened from a long-press on the (drifting) heart-rate strap.
        app.staticTexts["HRM-Pro:123456"].firstMatch.press(forDuration: 1.2)
        app.buttons["Find this device"].tap()
        XCTAssertTrue(app.navigationBars["Find"].waitForExistence(timeout: 5))
        sleep(8)
        snap("finder")
        app.swipeUp()
        snap("finder-2")
        app.buttons["Done"].tap()

        // The pretend iPhone switches address every 30 seconds; it should keep its row.
        sleep(30)
        snap("nearby-after-address-change")
        let phone = app.buttons.matching(NSPredicate(format: "label CONTAINS '2 addresses'")).firstMatch
        for _ in 0..<4 where !phone.exists { app.swipeUp(); sleep(1) }
        XCTAssertTrue(phone.waitForExistence(timeout: 10), "The phone should show two addresses on one row")
        phone.tap()
        sleep(3)
        for _ in 0..<10 where !app.staticTexts["Addresses and merges"].isHittable { app.swipeUp() }
        snap("detail-addresses")
    }

    /// Experiment mode end to end on the pretend washer: checklist, pin, write with confirmation,
    /// button-press test and the journal.
    func testExperimentMode() throws {
        app.tabBars.buttons["Settings"].tap()
        let toggle = app.switches["Experiment mode"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.switches.firstMatch.tap()
        XCTAssertTrue(app.buttons["All done, turn on"].waitForExistence(timeout: 5), "Turning it on shows the checklist")
        snap("experiment-checklist")
        app.buttons["All done, turn on"].tap()
        sleep(1)
        snap("experiment-settings")

        app.tabBars.buttons["Nearby"].tap()
        XCTAssertTrue(app.staticTexts["WSH-2041"].waitForExistence(timeout: 10))
        app.staticTexts["WSH-2041"].firstMatch.tap()
        let pin = app.buttons["Mark as “My device”…"]
        XCTAssertTrue(pin.waitForExistence(timeout: 10))
        pin.tap()
        XCTAssertTrue(app.buttons["Yes, it's mine: pin it"].waitForExistence(timeout: 5))
        snap("pin-confirmation")
        app.buttons["Yes, it's mine: pin it"].tap()
        sleep(2)
        snap("detail-pinned")

        let list = app.collectionViews.firstMatch
        for _ in 0..<8 where !app.buttons["Connect and explore…"].isHittable { list.swipeUp() }
        sleep(1)
        app.buttons["Connect and explore…"].tap()
        XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 5))
        app.buttons["Connect"].tap()
        XCTAssertTrue(app.buttons["Take snapshot"].waitForExistence(timeout: 15))
        sleep(1)
        snap("explorer-experiments")
        for _ in 0..<3 { list.swipeUp() }
        snap("explorer-writable")

        // A write: compose, confirm with the tick-box, send, see the result.
        app.buttons["Write…"].firstMatch.tap()
        let field = app.textFields["Bytes in hex, e.g. 01 00"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("01")
        sleep(1)
        snap("write-panel")
        for _ in 0..<6 where !app.buttons["Review and send…"].isHittable { app.swipeUp() }
        sleep(2)   // let scrolling stop, or the next tap only stops it

        snap("write-panel-2")
        app.buttons["Review and send…"].tap()
        let tick = app.buttons["I understand nobody has shown this is safe"]
        XCTAssertTrue(tick.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Send"].isEnabled, "Send waits for the tick-box on a never-seen write")
        app.swipeUp()
        sleep(1)
        tick.tap()
        snap("write-confirmation-ticked")
        XCTAssertTrue(app.buttons["Send"].isEnabled)
        snap("write-confirmation")
        app.buttons["Send"].tap()
        sleep(8)   // snapshot, write, two seconds of watching, snapshot
        for _ in 0..<6 where !app.staticTexts["Device confirmed the write"].exists { app.swipeUp(); sleep(1) }
        XCTAssertTrue(app.staticTexts["Device confirmed the write"].waitForExistence(timeout: 10))
        snap("write-result")
        app.swipeUp()
        snap("write-result-2")
        app.navigationBars["Write"].buttons["Done"].tap()

        // Learning without writing.
        for _ in 0..<5 where !app.buttons["Button-press test…"].isHittable { list.swipeDown() }
        sleep(1)
        app.buttons["Button-press test…"].tap()
        app.buttons["Take the “before” snapshot"].tap()
        XCTAssertTrue(app.buttons["Done, I pressed it"].waitForExistence(timeout: 15))
        snap("button-test-press")
        sleep(16)   // the pretend washer's door byte flips every 15 seconds
        app.buttons["Done, I pressed it"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'changed'")).firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        snap("button-test-compare")
        app.buttons["Close"].tap()

        app.navigationBars.buttons.firstMatch.tap()   // back to the device page
        sleep(2)
        for _ in 0..<8 where !app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Experiment journal'")).firstMatch.isHittable {
            list.swipeUp()
        }
        sleep(1)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Experiment journal'")).firstMatch.tap()
        sleep(2)
        snap("journal")
        app.cells.firstMatch.tap()
        sleep(1)
        snap("journal-entry")
    }

    private func snap(_ name: String) {
        shotNumber += 1
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] {
            let url = URL(fileURLWithPath: folder).appendingPathComponent(String(format: "%02d-%@.png", shotNumber, name))
            try? screenshot.pngRepresentation.write(to: url)
        }
    }
}
