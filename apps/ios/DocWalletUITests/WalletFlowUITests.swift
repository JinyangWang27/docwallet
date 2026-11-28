import XCTest

/// End-to-end flow on the simulator. Face ID itself can't be driven from UI tests, so these tests check that
/// protected values stay masked; reveal/copy are covered by unit tests and the manual device checklist.
final class WalletFlowUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(reset: Bool, language: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["DOCWALLET_DATA_SUFFIX"] = "UITests"
        if reset { app.launchArguments.append("-resetTestData") }
        if let language { app.launchArguments += ["-AppleLanguages", "(\(language))"] }
        app.launch()
        return app
    }

    /// Scrolls in short steps: the form builds its rows lazily, so a full swipe can carry a row that is merely
    /// hidden by the keyboard right off the screen, where it stops existing.
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        for _ in 0..<16 where !element.isHittable { from.press(forDuration: 0.05, thenDragTo: to) }
    }

    func testCreatePassportShowsValuesUntilHiddenAndLocksOnRelaunch() throws {
        var app = launch(reset: true)

        let name = app.textFields["onboardingName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Test Person")
        app.buttons["getStarted"].tap()

        XCTAssertTrue(app.staticTexts["No Documents Yet"].waitForExistence(timeout: 5))
        app.buttons["addDocument"].firstMatch.tap()
        app.buttons["type.passport"].tap()

        let surname = app.textFields["field.surname"]
        scrollTo(surname, in: app)
        surname.tap()
        surname.typeText("PERSON")
        let number = app.textFields["field.document_number"]
        scrollTo(number, in: app)
        number.tap()
        number.typeText("X0000000\n")  // return dismisses the keyboard
        let save = app.buttons["saveDocument"]
        for _ in 0..<8 where !save.exists { app.swipeDown() }  // the bar scrolls away on some devices
        save.tap()

        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Passport'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        snapshot(app, "wallet")

        // Unlocked session (a new wallet has nothing to unlock yet): protected values show until the eye hides them.
        row.tap()
        XCTAssertTrue(app.staticTexts["PERSON"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["X0000000"].waitForExistence(timeout: 5), "shown by default while unlocked")
        app.buttons["toggleProtected"].tap()
        XCTAssertTrue(app.staticTexts["Hidden"].waitForExistence(timeout: 5), "the eye masks protected values")
        XCTAssertFalse(app.staticTexts["X0000000"].exists)
        snapshot(app, "detail-hidden")
        app.buttons["toggleProtected"].tap()
        XCTAssertTrue(app.staticTexts["X0000000"].waitForExistence(timeout: 5))

        // Relaunch: the wallet is locked until Face ID (which UI tests can't pass); nothing shows behind it.
        app.terminate()
        app = launch(reset: false)
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Passport'")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["X0000000"].exists)
        snapshot(app, "locked")
    }

    func testCustomReminderDays() {
        let app = launch(reset: true)
        let name = app.textFields["onboardingName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Test Person")
        app.buttons["getStarted"].tap()
        app.buttons["addDocument"].firstMatch.tap()
        app.buttons["type.passport"].tap()

        // The form builds rows lazily, so the reminder row only exists once scrolled near it.
        XCTAssertTrue(app.buttons["type.passport"].waitForExistence(timeout: 1) || app.navigationBars.firstMatch.exists)
        let remind = app.buttons.matching(NSPredicate(format: "label CONTAINS 'days before expiry'")).firstMatch
        for _ in 0..<15 where !(remind.exists && remind.isHittable) { app.swipeUp() }
        XCTAssertTrue(remind.isHittable, app.debugDescription)
        remind.tap()
        app.buttons["Custom…"].tap()
        let days = app.alerts.textFields.firstMatch
        XCTAssertTrue(days.waitForExistence(timeout: 5))
        days.typeText("400")
        XCTAssertFalse(app.alerts.buttons["Set"].isEnabled, "outside 1–365")
        days.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue + "45")
        app.alerts.buttons["Set"].tap()
        XCTAssertTrue(app.buttons.containing(NSPredicate(format: "label CONTAINS '45 days before expiry'")).firstMatch
            .waitForExistence(timeout: 5))
        snapshot(app, "custom-reminder")
    }

    func testExportDocumentAsPDF() {
        let app = launch(reset: true)
        let name = app.textFields["onboardingName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Test Person")
        app.buttons["getStarted"].tap()
        app.buttons["addDocument"].firstMatch.tap()
        app.buttons["type.passport"].tap()
        let surname = app.textFields["field.surname"]
        scrollTo(surname, in: app)
        surname.tap()
        surname.typeText("PERSON\n")
        let save = app.buttons["saveDocument"]
        for _ in 0..<8 where !save.exists { app.swipeDown() }
        save.tap()

        let row = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Passport'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.staticTexts["PERSON"].waitForExistence(timeout: 5))
        // Secondary actions sit in the toolbar's overflow menu.
        let more = app.navigationBars.buttons.matching(NSPredicate(format: "label == 'More'")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        app.buttons["Export as PDF"].tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 10), "share sheet with the PDF")
        // File actions (Markup only appears for a real PDF or image) prove the sheet received the file itself.
        for action in ["Save to Files", "Print", "Markup"] {
            XCTAssertTrue(app.descendants(matching: .any)[action].waitForExistence(timeout: 5), "share sheet offers \(action)")
        }
        snapshot(app, "export-share")
    }

    func testSimplifiedChinese() {
        let app = launch(reset: true, language: "zh-Hans")
        XCTAssertTrue(app.buttons["getStarted"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["getStarted"].label, "开始使用")
        let name = app.textFields["onboardingName"]
        name.tap()
        name.typeText("测试")
        app.buttons["getStarted"].tap()
        XCTAssertTrue(app.staticTexts["还没有证件"].waitForExistence(timeout: 5))
        app.buttons["addDocument"].firstMatch.tap()
        XCTAssertTrue(app.buttons["type.passport"].waitForExistence(timeout: 5))
        snapshot(app, "zh-types")
        app.buttons["type.passport"].tap()
        XCTAssertTrue(app.staticTexts["护照号码"].waitForExistence(timeout: 5), "field labels from the core are localized")
        snapshot(app, "zh-editor")
    }

    private func snapshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
