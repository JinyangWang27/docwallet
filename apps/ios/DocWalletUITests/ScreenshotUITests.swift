import XCTest

/// Captures App Store screenshots from made-up data. Skipped unless `TEST_RUNNER_SCREENSHOT_DIR` is set:
///   TEST_RUNNER_SCREENSHOT_DIR=/abs/dir TEST_RUNNER_SCREENSHOT_LANG=zh-Hans xcodebuild ... test \
///     -only-testing:DocWalletUITests/ScreenshotUITests
final class ScreenshotUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testCaptureAppStoreScreenshots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SCREENSHOT_DIR"] else { throw XCTSkip("set TEST_RUNNER_SCREENSHOT_DIR to capture") }
        let language = env["SCREENSHOT_LANG"] ?? "en-GB"
        let locale = language.hasPrefix("zh") ? "zh_CN" : "en_GB"

        let app = XCUIApplication()
        app.launchEnvironment["DOCWALLET_DATA_SUFFIX"] = "Screenshots"
        app.launchArguments += [
            "-resetTestData", "-seedScreenshotData", "-AppleLanguages", "(\(language))", "-AppleLocale", locale,
        ]
        app.launch()

        let addButton = app.buttons["addDocument"].firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 15))
        sleep(1)
        save("1-wallet", dir)

        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", language.hasPrefix("zh") ? "护照" : "Passport"))
            .firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        sleep(1)
        save("2-detail", dir)
        app.navigationBars.buttons.firstMatch.tap()  // back to the wallet

        app.buttons["addDocument"].firstMatch.tap()
        XCTAssertTrue(app.buttons["type.passport"].waitForExistence(timeout: 5))
        sleep(1)
        save("3-add", dir)
    }

    private func save(_ name: String, _ dir: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        XCTAssertNoThrow(try png.write(to: url))
    }
}
