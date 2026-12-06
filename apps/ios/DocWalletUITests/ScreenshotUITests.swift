import XCTest

/// Captures screenshots from made-up data. Skipped unless `TEST_RUNNER_SCREENSHOT_DIR` is set:
///   TEST_RUNNER_SCREENSHOT_DIR=/abs/dir TEST_RUNNER_SCREENSHOT_LANG=zh-Hans xcodebuild ... test \
///     -only-testing:DocWalletUITests/ScreenshotUITests
/// The simulator's appearance (light or dark) is used as it is; set it with `xcrun simctl ui <device> appearance`.
final class ScreenshotUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(_ language: String, extra: [String] = []) -> XCUIApplication {
        let locale = language.hasPrefix("zh") ? "zh_CN" : "en_GB"
        let app = XCUIApplication()
        app.launchEnvironment["DOCWALLET_DATA_SUFFIX"] = "Screenshots"
        app.launchArguments += [
            "-resetTestData", "-seedScreenshotData", "-uiTestSampleImport", "-AppleLanguages", "(\(language))",
            "-AppleLocale", locale,
        ] + extra
        app.launch()
        return app
    }

    func testCaptureAppStoreScreenshots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SCREENSHOT_DIR"] else { throw XCTSkip("set TEST_RUNNER_SCREENSHOT_DIR to capture") }
        let language = env["SCREENSHOT_LANG"] ?? "en-GB"
        let zh = language.hasPrefix("zh")
        let app = launch(language)

        let addButton = app.buttons["addDocument"].firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 15))
        sleep(1)
        save("1-wallet", dir)

        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", zh ? "护照" : "Passport")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        sleep(1)
        save("2-detail", dir)
        app.swipeUp()
        sleep(1)
        save("2b-detail-attachments", dir)
        app.navigationBars.buttons.firstMatch.tap()  // back to the wallet

        addButton.tap()
        XCTAssertTrue(app.buttons["add.manual"].waitForExistence(timeout: 5))
        sleep(1)
        save("3-add", dir)
        app.buttons["add.manual"].tap()
        XCTAssertTrue(app.buttons["type.passport"].waitForExistence(timeout: 5))
        sleep(1)
        save("3b-types", dir)
        app.navigationBars.buttons.firstMatch.tap()

        app.buttons["add.photos"].tap()
        let next = app.buttons["reviewContinue"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        XCTAssertTrue(next.waitForEnabled(timeout: 60))
        sleep(1)
        save("4-review", dir)
        next.tap()
        XCTAssertTrue(app.buttons["changeType"].waitForExistence(timeout: 60))
        sleep(1)
        save("5-editor", dir)
        app.swipeUp()
        sleep(1)
        save("5b-editor-more", dir)
    }

    /// The home screen at an accessibility text size.
    func testCaptureLargeText() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SCREENSHOT_DIR"] else { throw XCTSkip("set TEST_RUNNER_SCREENSHOT_DIR to capture") }
        let app = launch(
            env["SCREENSHOT_LANG"] ?? "en-GB",
            extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        XCTAssertTrue(app.buttons["addDocument"].firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        save("6-wallet-large-text", dir)
    }

    /// The Settings screen, top to bottom.
    func testCaptureSettings() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SCREENSHOT_DIR"] else { throw XCTSkip("set TEST_RUNNER_SCREENSHOT_DIR to capture") }
        let app = launch(env["SCREENSHOT_LANG"] ?? "en-GB")
        let settings = app.buttons["settingsButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(app.buttons["languagePicker"].waitForExistence(timeout: 5))
        sleep(1)
        save("settings-1", dir)
        for page in 2...5 {
            app.swipeUp()
            sleep(1)
            save("settings-\(page)", dir)
        }
    }

    /// A marriage certificate in three versions (original, attestation, translation): the detail screen with
    /// the version chips, a switched version, the show mode, and the same at a large text size.
    /// `TEST_RUNNER_SCREENSHOT_PREFIX` names the files (e.g. `light-`).
    func testCaptureVersions() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SCREENSHOT_DIR"] else { throw XCTSkip("set TEST_RUNNER_SCREENSHOT_DIR to capture") }
        let language = env["SCREENSHOT_LANG"] ?? "en-GB"
        let prefix = env["SCREENSHOT_PREFIX"] ?? ""
        var extra = ["-seedVersions"]
        if let size = env["SCREENSHOT_TEXT_SIZE"] { extra += ["-UIPreferredContentSizeCategoryName", size] }
        let app = launch(language, extra: extra)
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", language.hasPrefix("zh") ? "结婚证" : "Marriage")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        let tip = app.buttons["dismissProtectionTip"]
        if tip.waitForExistence(timeout: 3) { tip.tap() }
        sleep(1)
        save("\(prefix)versions-1-detail-top", dir)
        let chip = app.buttons["version.2"]
        for _ in 0..<6 where !chip.isHittable { app.swipeUp() }
        sleep(1)
        save("\(prefix)versions-2-original", dir)
        chip.tap()
        sleep(1)
        save("\(prefix)versions-3-translation", dir)
        app.buttons["showVersion"].tap()
        XCTAssertTrue(app.buttons["closeFullScreen"].waitForExistence(timeout: 10))
        sleep(2)
        save("\(prefix)versions-4-show", dir)
        app.buttons["closeFullScreen"].tap()
        app.navigationBars.buttons.matching(NSPredicate(format: "label == 'More' OR label == '更多'")).firstMatch.tap()
        let manage = app.buttons[language.hasPrefix("zh") ? "管理版本…" : "Manage Versions…"]
        if manage.waitForExistence(timeout: 3) {
            manage.tap()
            sleep(1)
            save("\(prefix)versions-5-manage", dir)
            app.buttons["manageVersion.2"].tap()
            sleep(1)
            save("\(prefix)versions-6-edit", dir)
        }
    }

    /// The degree, police clearance and professional licence types: the wallet with their cards, each card's
    /// detail, and the type list where they sit.
    func testCaptureNewTypes() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SCREENSHOT_DIR"] else { throw XCTSkip("set TEST_RUNNER_SCREENSHOT_DIR to capture") }
        let zh = (env["SCREENSHOT_LANG"] ?? "en-GB").hasPrefix("zh")
        let app = launch(env["SCREENSHOT_LANG"] ?? "en-GB", extra: ["-seedNewTypes"])
        let addButton = app.buttons["addDocument"].firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 15))
        sleep(1)
        save("wallet-1", dir)
        for page in 2...4 {
            app.swipeUp()
            sleep(1)
            save("wallet-\(page)", dir)
        }
        let cards = [
            ("degree", zh ? "学历学位证书" : "Degree"),
            ("clearance", zh ? "无犯罪记录证明" : "Police Clearance"),
            ("licence", zh ? "执业证书" : "Professional Licence"),
        ]
        for (name, label) in cards {
            let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
            for _ in 0..<6 where !(card.exists && card.isHittable) { app.swipeUp() }
            for _ in 0..<6 where !(card.exists && card.isHittable) { app.swipeDown() }
            XCTAssertTrue(card.isHittable, name)
            card.tap()
            let tip = app.buttons["dismissProtectionTip"]
            if tip.waitForExistence(timeout: 2) { tip.tap() }
            sleep(1)
            save("\(name)-detail", dir)
            app.swipeUp()
            sleep(1)
            save("\(name)-detail-2", dir)
            app.navigationBars.buttons.firstMatch.tap()
            sleep(1)
        }
        for _ in 0..<6 { app.swipeDown() }
        addButton.tap()
        XCTAssertTrue(app.buttons["add.manual"].waitForExistence(timeout: 5))
        app.buttons["add.manual"].tap()
        XCTAssertTrue(app.buttons["type.passport"].waitForExistence(timeout: 5))
        sleep(1)
        save("types-1", dir)
        app.swipeUp()
        sleep(1)
        save("types-2", dir)
        app.swipeUp()
        sleep(1)
        save("types-3", dir)
        app.buttons["type.professional_licence"].tap()
        XCTAssertTrue(app.textFields["field.profession"].waitForExistence(timeout: 5))
        sleep(1)
        save("licence-editor", dir)
        app.swipeUp()
        sleep(1)
        save("licence-editor-2", dir)
    }

    private func save(_ name: String, _ dir: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        XCTAssertNoThrow(try png.write(to: url))
    }
}
