import XCTest

/// End-to-end flow on the simulator. Face ID itself can't be driven from UI tests, so these tests check that
/// protected values stay masked; reveal/copy are covered by unit tests and the manual device checklist.
final class WalletFlowUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Tests run in English unless they pass another language; `nil` uses the app's own language setting
    /// (so a choice left behind by `testLanguageSetting` can't leak into other tests).
    private func launch(reset: Bool, language: String? = "en") -> XCUIApplication {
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
        addManually(.passport, in: app)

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
        // The one-time tip about protected details sits above them on a fresh install.
        let tip = app.buttons["dismissProtectionTip"]
        if tip.waitForExistence(timeout: 5) { tip.tap() }
        XCTAssertTrue(showing("PERSON", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(showing("X0000000", in: app).waitForExistence(timeout: 10), "shown by default while unlocked")
        app.buttons["toggleProtected"].tap()
        XCTAssertTrue(showing("Hidden", in: app).waitForExistence(timeout: 5), "the eye masks protected values")
        XCTAssertFalse(showing("X0000000", in: app).exists)
        snapshot(app, "detail-hidden")
        app.buttons["toggleProtected"].tap()
        XCTAssertTrue(showing("X0000000", in: app).waitForExistence(timeout: 5))

        // Relaunch: the wallet is locked until Face ID (which UI tests can't pass); nothing shows behind it.
        app.terminate()
        app = launch(reset: false)
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons.containing(NSPredicate(format: "label CONTAINS 'Passport'")).firstMatch.exists)
        XCTAssertFalse(showing("X0000000", in: app).exists)
        snapshot(app, "locked")
    }

    func testCustomReminderDays() {
        let app = launch(reset: true)
        let name = app.textFields["onboardingName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Test Person")
        app.buttons["getStarted"].tap()
        addManually(.passport, in: app)

        // The form builds rows lazily, so the reminder row only exists once scrolled near it.
        XCTAssertTrue(app.buttons["type.passport"].waitForExistence(timeout: 1) || app.navigationBars.firstMatch.exists)
        // The reminder is in view, not under "More details".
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
        addManually(.passport, in: app)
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
        XCTAssertTrue(showing("PERSON", in: app).waitForExistence(timeout: 5))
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
        XCTAssertTrue(app.buttons["add.manual"].waitForExistence(timeout: 5))
        snapshot(app, "zh-add")
        app.buttons["add.manual"].tap()
        XCTAssertTrue(app.buttons["type.passport"].waitForExistence(timeout: 5))
        snapshot(app, "zh-types")
        app.buttons["type.passport"].tap()
        XCTAssertTrue(app.staticTexts["护照号码"].waitForExistence(timeout: 5), "field labels from the core are localized")
        snapshot(app, "zh-editor")
    }

    /// The choice is made in an English session (the launch argument wins over the stored choice), so the menus can
    /// be found by their English labels whatever the simulator's language or a choice left by an earlier run; its
    /// effect is checked in launches without the argument.
    func testLanguageSetting() {
        chooseLanguage("System")
        let system = getStartedLabel()

        // Switch to whichever language the system isn't using, so the check can't pass by accident.
        let (option, expected) = system == "开始使用" ? ("English", "Get Started") : ("简体中文", "开始使用")
        let app = chooseLanguage(option)
        XCTAssertTrue(app.staticTexts["Close DocWallet in the app switcher and open it again to switch the language."].exists)
        XCTAssertEqual(getStartedLabel(), expected, "the choice applies on the next launch")

        chooseLanguage("System")
        XCTAssertEqual(getStartedLabel(), system, "back to the system language")
    }

    private func getStartedLabel() -> String {
        let app = launch(reset: true, language: nil)
        XCTAssertTrue(app.buttons["getStarted"].waitForExistence(timeout: 10))
        return app.buttons["getStarted"].label
    }

    @discardableResult
    private func chooseLanguage(_ option: String) -> XCUIApplication {
        let app = launch(reset: true)
        onboard(app)
        app.buttons["settingsButton"].tap()
        let picker = app.buttons["languagePicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        app.buttons[option].tap()
        return app
    }

    /// Opens Settings from the home screen and scrolls until `element` can be tapped.
    private func openSettings(_ app: XCUIApplication, showing element: XCUIElement) {
        app.buttons["settingsButton"].tap()
        XCTAssertTrue(app.buttons["languagePicker"].waitForExistence(timeout: 5))
        for _ in 0..<12 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable)
    }

    /// The appearance is remembered across launches; `-resetTestData` puts it back to System.
    func testAppearanceSetting() {
        var app = launch(reset: true)
        onboard(app)
        let picker = app.buttons["appearancePicker"]
        openSettings(app, showing: picker)
        XCTAssertTrue(picker.label.contains("System"), picker.label)
        // Both directions, so the check holds whatever the simulator's own appearance is. The sampled point is
        // the margin beside the form, in the sheet.
        picker.tap()
        app.buttons["Light"].tap()
        XCTAssertTrue(picker.waitForLabel(containing: "Light", timeout: 5))
        sleep(1)
        XCTAssertGreaterThan(brightness(of: app, atX: 0.02, y: 0.6), 0.8, "the settings sheet is light")
        picker.tap()
        app.buttons["Dark"].tap()
        XCTAssertTrue(picker.waitForLabel(containing: "Dark", timeout: 5))
        sleep(1)
        XCTAssertLessThan(brightness(of: app, atX: 0.02, y: 0.6), 0.2, "the settings sheet is dark")
        snapshot(app, "settings-dark")

        // Relaunched, the wallet is locked (Face ID can't be passed here). The lock screen is its own window, so
        // its dark background shows both that the choice was remembered and that it reaches every window.
        app.terminate()
        app = launch(reset: false)
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10), "a wallet with a person starts locked")
        sleep(1)
        XCTAssertLessThan(brightness(of: app, atX: 0.5, y: 0.85), 0.2, "the lock screen is dark")
        app.terminate()

        app = launch(reset: true)
        onboard(app)
        openSettings(app, showing: app.buttons["appearancePicker"])
        XCTAssertTrue(app.buttons["appearancePicker"].label.contains("System"), "reset puts the appearance back")
    }

    /// "Immediately" locks on a trip to the home screen; the default (five minutes) doesn't.
    func testAutoLockSetting() {
        let app = launch(reset: true)
        onboard(app)
        let picker = app.buttons["autoLockPicker"]
        openSettings(app, showing: picker)
        XCTAssertTrue(picker.label.contains("After 5 minutes"), picker.label)
        app.buttons["Done"].tap()

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["addDocument"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["unlock"].exists, "a quick trip away keeps the session")

        openSettings(app, showing: picker)
        picker.tap()
        app.buttons["Immediately"].tap()
        XCTAssertTrue(picker.waitForLabel(containing: "Immediately", timeout: 5))
        XCTAssertTrue(app.staticTexts["DocWallet locks as soon as you leave it."].exists)

        // An erased (empty) wallet has nothing to lock: a trip away during onboarding mustn't make creating the
        // first person ask for Face ID, which would fail here.
        let erase = app.buttons["Erase All Data"]
        for _ in 0..<12 where !erase.isHittable { app.swipeUp() }
        erase.tap()
        app.buttons["Erase Everything"].tap()
        XCTAssertTrue(app.textFields["onboardingName"].waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertFalse(app.buttons["unlock"].waitForExistence(timeout: 3))
        onboard(app)

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.buttons["unlock"].waitForExistence(timeout: 10), "locked as soon as it left")
    }

    /// Show Tips Again brings back the protection tip after it was dismissed. Mail, Safari and the App Store
    /// can't be checked here beyond the rows being there.
    func testResetTipsAndHelpRows() {
        let app = XCUIApplication()
        app.launchEnvironment["DOCWALLET_DATA_SUFFIX"] = "UITests"
        app.launchArguments += ["-resetTestData", "-seedScreenshotData", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Passport' AND label CONTAINS 'Emma'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        let tip = app.buttons["dismissProtectionTip"]
        XCTAssertTrue(tip.waitForExistence(timeout: 5))
        tip.tap()
        XCTAssertFalse(tip.waitForExistence(timeout: 2))
        app.navigationBars.buttons.firstMatch.tap()  // back to the wallet

        let reset = app.buttons["resetTips"]
        openSettings(app, showing: reset)
        for row in ["helpFeedback", "supportWebsite", "privacyPolicy"] {
            XCTAssertTrue(app.descendants(matching: .any)[row].exists, row)  // links aren't buttons
        }
        XCTAssertTrue(app.buttons["helpFeedback"].label.contains("jinyang.wang27@outlook.com"))
        XCTAssertFalse(app.descendants(matching: .any)["rateApp"].exists, "hidden until DocWallet is on the App Store")
        XCTAssertFalse(app.descendants(matching: .any)["shareApp"].exists, "hidden until DocWallet is on the App Store")
        snapshot(app, "settings-help")
        reset.tap()
        XCTAssertTrue(app.alerts["Tips Will Show Again"].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        app.buttons["Done"].tap()

        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        XCTAssertTrue(tip.waitForExistence(timeout: 5), "the tip shows again")
    }

    /// Scan-first add flow with a made-up passport page in place of the Photos picker (see
    /// `ImportLoader.sample`): the type is worked out and the editor opens filled in; the type can be changed.
    func testImportDetectsTypeAndFillsEditor() {
        let app = XCUIApplication()
        app.launchEnvironment["DOCWALLET_DATA_SUFFIX"] = "UITests"
        app.launchArguments += ["-resetTestData", "-uiTestSampleImport", "-AppleLanguages", "(en)"]
        app.launch()
        onboard(app)
        app.buttons["addDocument"].firstMatch.tap()
        XCTAssertTrue(app.buttons["add.scan"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["add.files"].exists)
        snapshot(app, "add-choose")
        app.buttons["add.photos"].tap()

        // Review before reading: the sample is sideways and is turned upright automatically.
        let next = app.buttons["reviewContinue"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        XCTAssertTrue(next.waitForEnabled(timeout: 60), "straightening finishes")
        XCTAssertTrue(app.buttons["rotatePage"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["Top left corner"].exists, "crop corners can be dragged")
        snapshot(app, "add-review")
        // Four turns bring it back to the automatic result.
        for _ in 0..<4 { app.buttons["rotatePage"].tap() }
        next.tap()

        XCTAssertTrue(app.staticTexts["Recognised from the scan"].waitForExistence(timeout: 60), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Passport"].exists)
        let surname = app.textFields["field.surname"]
        XCTAssertTrue(surname.waitForExistence(timeout: 5))
        XCTAssertEqual(surname.value as? String, "ERIKSSON")
        snapshot(app, "add-editor-detected")

        // A wrong guess can be changed; typed-in values for shared fields carry over, scanned ones are re-read.
        app.buttons["changeType"].tap()
        XCTAssertTrue(app.buttons["type.national_id"].waitForExistence(timeout: 5))
        app.buttons["type.national_id"].tap()
        XCTAssertTrue(app.staticTexts["National ID Card"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Recognised from the scan"].exists)
        XCTAssertEqual(app.textFields["field.surname"].value as? String, "ERIKSSON", "filled again from the same scan")
    }

    /// Changing the type asks first when a value the user typed has no field in the new type.
    func testChangingTypeAsksBeforeDroppingTypedValues() {
        let app = launch(reset: true)
        onboard(app)
        addManually(.passport, in: app)
        let surname = app.textFields["field.surname"]
        scrollTo(surname, in: app)
        surname.tap()
        surname.typeText("PERSON\n")

        app.buttons["changeType"].tap()
        XCTAssertTrue(app.buttons["type.bank_card"].waitForExistence(timeout: 5))
        app.buttons["type.bank_card"].tap()
        let confirm = app.buttons["confirmChangeType"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "a bank card has no surname, so the change is confirmed first")
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Bank Card"].waitForExistence(timeout: 5))
    }

    /// Manual path: the type list puts common types first and can be searched.
    func testTypeListSearch() {
        let app = launch(reset: true)
        onboard(app)
        app.buttons["addDocument"].firstMatch.tap()
        app.buttons["add.manual"].tap()
        XCTAssertTrue(app.buttons["type.passport"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Common"].exists)
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("marr")
        XCTAssertTrue(app.buttons["type.marriage_certificate"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["type.passport"].exists)
        app.buttons["type.marriage_certificate"].tap()
        XCTAssertTrue(app.staticTexts["Marriage Certificate"].waitForExistence(timeout: 5))
    }

    /// A degree added by hand: found in the type list under Education & Career, saved with its own fields, and
    /// shown without an expiry or reminder (degrees don't expire).
    func testCreateDegreeManually() {
        let app = launch(reset: true)
        onboard(app)
        app.buttons["addDocument"].firstMatch.tap()
        app.buttons["add.manual"].tap()
        XCTAssertTrue(app.buttons["type.passport"].waitForExistence(timeout: 5))
        // Not among the common types: it sits in its category further down.
        let degreeRow = app.buttons["type.degree"]
        for _ in 0..<10 where !(degreeRow.exists && degreeRow.isHittable) { app.swipeUp() }
        XCTAssertTrue(degreeRow.isHittable)
        XCTAssertTrue(app.staticTexts["Education & Career"].exists)
        degreeRow.tap()

        let qualification = app.textFields["field.qualification"]
        XCTAssertTrue(qualification.waitForExistence(timeout: 5))
        qualification.tap()
        qualification.typeText("Bachelor of Engineering")
        let institution = app.textFields["field.institution"]
        scrollTo(institution, in: app)
        institution.tap()
        institution.typeText("Example University")
        let number = app.textFields["field.certificate_number"]
        scrollTo(number, in: app)
        number.tap()
        number.typeText("UOE-2019-04512\n")
        XCTAssertFalse(
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'days before expiry'")).firstMatch.exists,
            "a degree has no reminder")
        let save = app.buttons["saveDocument"]
        for _ in 0..<8 where !save.exists { app.swipeDown() }
        save.tap()

        let card = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Degree'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        snapshot(app, "degree-wallet")
        card.tap()
        let tip = app.buttons["dismissProtectionTip"]
        if tip.waitForExistence(timeout: 3) { tip.tap() }
        XCTAssertTrue(showing("Bachelor of Engineering", in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(showing("Example University", in: app).exists)
        // Public by default: shown even with protected values hidden.
        XCTAssertTrue(showing("UOE-2019-04512", in: app).exists)
        XCTAssertFalse(app.staticTexts["Reminder"].exists, "no expiry, so no reminder row")
        XCTAssertTrue(app.staticTexts["Date awarded"].exists, "the validity row names the award date")
        snapshot(app, "degree-detail")
    }

    /// With several people, the holder switch at the top shows one person's documents; People, Trip Check and
    /// Settings are buttons on the home screen itself.
    func testHolderSwitchAndVisibleShortcuts() {
        let app = XCUIApplication()
        app.launchEnvironment["DOCWALLET_DATA_SUFFIX"] = "UITests"
        app.launchArguments += ["-resetTestData", "-seedScreenshotData", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        let everyone = app.buttons["holder.everyone"]
        XCTAssertTrue(everyone.waitForExistence(timeout: 15))
        XCTAssertTrue(everyone.isSelected)
        let cards = { (text: String) in app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)) }
        XCTAssertTrue(cards("Driving Licence").firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Recently added"].exists)

        let leo = app.buttons["Leo Carter"]
        leo.tap()
        XCTAssertTrue(leo.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertFalse(everyone.isSelected)
        XCTAssertFalse(cards("Driving Licence").firstMatch.exists, "Emma's licence is hidden")
        XCTAssertTrue(cards("Birth Certificate").firstMatch.exists)
        everyone.tap()
        XCTAssertTrue(cards("Driving Licence").firstMatch.waitForExistence(timeout: 5))

        for shortcut in ["settingsButton", "peopleButton", "tripCheckButton"] {
            XCTAssertTrue(app.buttons[shortcut].isHittable, shortcut)
        }
        app.buttons["tripCheckButton"].tap()
        XCTAssertTrue(app.navigationBars["Trip Check"].waitForExistence(timeout: 5))
    }

    /// Any element whose label contains `text` (a detail row reads as one element: "Surname, PERSON").
    private func showing(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Detail screen: a tap on a row copies it, the protection tip goes once dismissed, and an attachment can be
    /// shown full screen.
    func testDetailCopyTipAndFullScreenAttachment() {
        let app = XCUIApplication()
        app.launchEnvironment["DOCWALLET_DATA_SUFFIX"] = "UITests"
        app.launchArguments += ["-resetTestData", "-seedScreenshotData", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Passport' AND label CONTAINS 'Emma'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()

        let tip = app.buttons["dismissProtectionTip"]
        XCTAssertTrue(tip.waitForExistence(timeout: 5))
        tip.tap()
        XCTAssertFalse(tip.waitForExistence(timeout: 2))

        let number = app.buttons["fieldRow.document_number"]
        XCTAssertTrue(number.waitForExistence(timeout: 5))
        number.tap()
        XCTAssertTrue(showing("Copied", in: app).waitForExistence(timeout: 5), "a tap anywhere on the row copies")
        snapshot(app, "detail-copied")

        let attachment = app.buttons["attachment.0"]
        for _ in 0..<6 where !attachment.isHittable { app.swipeUp() }
        attachment.tap()
        let show = app.buttons["showFullScreen"]
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        show.tap()
        let close = app.buttons["closeFullScreen"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        snapshot(app, "attachment-full-screen")
        close.tap()
        // The preview hands over to the document's show mode; closing it returns to the document.
        XCTAssertTrue(attachment.waitForExistence(timeout: 5))

        // The tip stays dismissed on other documents too.
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Passport' AND label CONTAINS 'Leo'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["fieldRow.document_number"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["dismissProtectionTip"].exists)
    }

    private func openMore(_ app: XCUIApplication) {
        let more = app.navigationBars.buttons.matching(NSPredicate(format: "label == 'More'")).firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
    }

    /// A document with one version looks as before; "Add Version…" adds pages from Photos (through the import
    /// review) as an Arabic translation, chips then switch between the versions, and deleting one goes back.
    func testAddVersionFromPhotosSwitchAndDelete() {
        let app = XCUIApplication()
        app.launchEnvironment["DOCWALLET_DATA_SUFFIX"] = "UITests"
        app.launchArguments += [
            "-resetTestData", "-seedScreenshotData", "-uiTestSampleImport", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB",
        ]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Passport' AND label CONTAINS 'Emma'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        let tip = app.buttons["dismissProtectionTip"]
        if tip.waitForExistence(timeout: 5) { tip.tap() }
        XCTAssertTrue(app.buttons["fieldRow.document_number"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["version.0"].exists, "one version: no version UI")

        openMore(app)
        app.buttons["Add Version…"].tap()
        XCTAssertTrue(app.buttons["saveVersion"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["saveVersion"].isEnabled, "nothing to save without pages")
        app.buttons["addVersion.photos"].tap()
        let next = app.buttons["reviewContinue"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        XCTAssertTrue(next.waitForEnabled(timeout: 60), "straightening finishes")
        next.tap()
        XCTAssertTrue(app.textFields["Label"].waitForExistence(timeout: 10), "the reviewed page is listed")
        XCTAssertEqual(app.textFields["Label"].value as? String, "Front")
        app.buttons["versionLanguage"].tap()
        let arabic = app.buttons["language.ar"]
        XCTAssertTrue(arabic.waitForExistence(timeout: 5))
        arabic.tap()
        XCTAssertTrue(showing("Arabic", in: app).waitForExistence(timeout: 5))
        snapshot(app, "add-version")
        app.buttons["saveVersion"].tap()

        let original = app.buttons["version.0"]
        let translation = app.buttons["version.1"]
        XCTAssertTrue(app.buttons["fieldRow.document_number"].waitForExistence(timeout: 10), "back on the detail")
        for _ in 0..<6 where !translation.isHittable { app.swipeUp() }  // the list builds rows lazily
        XCTAssertTrue(translation.waitForExistence(timeout: 5))
        XCTAssertTrue(translation.label.contains("Translation") && translation.label.contains("Arabic"), translation.label)
        XCTAssertTrue(translation.isSelected, "the new version is shown")
        XCTAssertTrue(app.buttons["fieldRow.document_number"].exists, "the details are the document's, unchanged")
        snapshot(app, "detail-two-versions")
        original.tap()
        XCTAssertTrue(original.isSelected)
        translation.tap()
        XCTAssertTrue(translation.isSelected)

        // Delete the translation: back to a single version, without version UI.
        openMore(app)
        app.buttons["Manage Versions…"].tap()
        let row = app.buttons["manageVersion.1"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        let confirm = app.buttons["confirmDeleteVersion"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertFalse(app.buttons["manageVersion.1"].waitForExistence(timeout: 2))
        app.buttons["Done"].firstMatch.tap()
        let page = app.buttons["attachment.0"]
        XCTAssertTrue(page.waitForExistence(timeout: 5), "the original's page is still there")
        XCTAssertFalse(app.buttons["version.0"].exists, "one version again: no version UI")
    }

    /// Three versions: chips switch the pages shown, and the full-screen show mode opens on the chosen version
    /// and can switch versions itself.
    func testSwitchVersionsAndShowFullScreen() {
        let app = XCUIApplication()
        app.launchEnvironment["DOCWALLET_DATA_SUFFIX"] = "UITests"
        app.launchArguments += [
            "-resetTestData", "-seedScreenshotData", "-seedVersions", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB",
        ]
        app.launch()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Marriage'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        card.tap()
        let tip = app.buttons["dismissProtectionTip"]
        if tip.waitForExistence(timeout: 5) { tip.tap() }

        let translation = app.buttons["version.2"]
        for _ in 0..<6 where !translation.isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["version.0"].isSelected, "opens on the first version")
        XCTAssertTrue(showing("Front", in: app).exists)
        translation.tap()
        XCTAssertTrue(translation.isSelected)
        XCTAssertTrue(showing("Page 3", in: app).waitForExistence(timeout: 5), "the translation's three pages")
        XCTAssertFalse(showing("Front", in: app).exists)

        app.buttons["showVersion"].tap()
        let close = app.buttons["closeFullScreen"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        let shownTranslation = app.buttons["shownVersion.2"]
        XCTAssertTrue(shownTranslation.waitForExistence(timeout: 5))
        XCTAssertTrue(shownTranslation.isSelected, "show mode opens on the selected version")
        snapshot(app, "versions-full-screen")
        app.buttons["shownVersion.1"].tap()
        XCTAssertTrue(app.buttons["shownVersion.1"].isSelected)
        XCTAssertTrue(close.exists)
        close.tap()
        XCTAssertTrue(app.buttons["showVersion"].waitForExistence(timeout: 5))
    }

    /// A typed day outside the days the wheel allows (a birth date in the future) can't be saved.
    func testTypedDateOutsideTheAllowedDaysIsRefused() {
        let app = launch(reset: true)
        onboard(app)
        addManually(.passport, in: app)
        let more = app.buttons["moreDetails"]
        scrollTo(more, in: app)
        more.tap()
        let birth = app.buttons["Date of birth"].firstMatch  // rows under More take its identifier
        scrollTo(birth, in: app)
        birth.tap()
        let typed = app.textFields["typedDate"]
        XCTAssertTrue(typed.waitForExistence(timeout: 5))
        typed.tap()
        typed.typeText("31.12.2099")
        let done = app.buttons["dateDone"]
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH \"Can't be after\"")).firstMatch
            .waitForExistence(timeout: 5))
        XCTAssertFalse(done.isEnabled)
        typed.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 10) + "31.12.1990")
        XCTAssertTrue(done.waitForEnabled(timeout: 5))
        done.tap()
        XCTAssertTrue(birth.waitForExistence(timeout: 5))
        XCTAssertTrue((birth.value as? String)?.contains("1990") ?? false, String(describing: birth.value))
    }

    /// Editor: dates open on a sensible day and typed dates are normalised by the core; Cancel only asks when
    /// something changed; protection is changed from its own sheet, not a lock on every row.
    func testEditorDatesCancelAndProtection() {
        let app = launch(reset: true)
        onboard(app)
        addManually(.passport, in: app)

        // Nothing changed: Cancel closes without asking.
        app.buttons["cancelEditing"].tap()
        XCTAssertTrue(app.buttons["addDocument"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Discard Changes"].exists)

        addManually(.passport, in: app)
        let expiry = app.buttons["field.expiry_date"]
        scrollTo(expiry, in: app)
        XCTAssertEqual(expiry.value as? String, "Not set")
        expiry.tap()
        let wheel = app.pickerWheels.element(boundBy: 2)
        XCTAssertTrue(wheel.waitForExistence(timeout: 5))
        let year = Calendar.current.component(.year, from: .now)
        XCTAssertTrue((wheel.value as? String).flatMap(Int.init).map { $0 > year } ?? false, "an expiry opens years ahead: \(String(describing: wheel.value))")
        snapshot(app, "editor-date-picker")
        let typed = app.textFields["typedDate"]
        typed.tap()
        typed.typeText("31.12.2030")
        app.buttons["dateDone"].tap()
        XCTAssertTrue(expiry.waitForExistence(timeout: 5))
        XCTAssertTrue((expiry.value as? String)?.contains("2030") ?? false, "typed date normalised: \(String(describing: expiry.value))")

        XCTAssertFalse(app.buttons["Protected"].exists, "no lock toggle on the rows")
        let protection = app.buttons["protectionSettings"]
        scrollTo(protection, in: app)
        protection.tap()
        XCTAssertTrue(app.navigationBars["Protected Details"].waitForExistence(timeout: 5))
        snapshot(app, "editor-protection")
        app.buttons["Done"].tap()

        // Something changed: Cancel asks first.
        app.buttons["cancelEditing"].tap()
        XCTAssertTrue(app.buttons["Discard Changes"].waitForExistence(timeout: 5))
        app.buttons["Discard Changes"].tap()
        XCTAssertTrue(app.buttons["addDocument"].firstMatch.waitForExistence(timeout: 5))
    }

    /// iPad: the list and the chosen document side by side. Runs on iPad destinations only.
    func testWideLayoutShowsDetailBesideList() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad layout") }
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchEnvironment["DOCWALLET_DATA_SUFFIX"] = "UITests"
        app.launchArguments += ["-resetTestData", "-seedScreenshotData", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Choose a Document"].waitForExistence(timeout: 15))
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Driving Licence'")).firstMatch
        card.tap()
        XCTAssertTrue(app.buttons["fieldRow.surname"].waitForExistence(timeout: 5), "detail beside the list")
        XCTAssertTrue(card.isHittable, "the list stays in view")
        XCTAssertTrue(card.isSelected)
        snapshot(app, "ipad-split")
    }

    private enum AddType: String { case passport }

    private func addManually(_ type: AddType, in app: XCUIApplication) {
        app.buttons["addDocument"].firstMatch.tap()
        let manual = app.buttons["add.manual"]
        XCTAssertTrue(manual.waitForExistence(timeout: 5))
        manual.tap()
        let row = app.buttons["type.\(type.rawValue)"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
    }

    private func onboard(_ app: XCUIApplication) {
        let name = app.textFields["onboardingName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Test")
        app.buttons["getStarted"].tap()
        XCTAssertTrue(app.buttons["addDocument"].firstMatch.waitForExistence(timeout: 5))
    }

    /// Brightness (0 black … 1 white) of one point of the screen, given as fractions of its size.
    private func brightness(of app: XCUIApplication, atX x: CGFloat, y: CGFloat) -> CGFloat {
        guard let image = app.screenshot().image.cgImage else { return -1 }
        let point = CGRect(x: Int(CGFloat(image.width) * x), y: Int(CGFloat(image.height) * y), width: 1, height: 1)
        guard let pixel = image.cropping(to: point) else { return -1 }
        var rgba = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (CGFloat(rgba[0]) + CGFloat(rgba[1]) + CGFloat(rgba[2])) / (3 * 255)
    }

    private func snapshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

extension XCUIElement {
    func waitForLabel(containing text: String, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    func waitForEnabled(timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: self)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }
}
