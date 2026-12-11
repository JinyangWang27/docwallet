import LocalAuthentication
import SwiftData
import SwiftUI
import XCTest

@testable import DocWallet

final class VaultTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "vault-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func vault(_ keys: InMemoryKeyStore) -> Vault { Vault(keyStore: keys, markerURL: dir.appending(path: "marker")) }

    func testRoundTripAndCiphertextHidesPlaintext() throws {
        let keys = InMemoryKeyStore()
        let v = vault(keys)
        let id = UUID()
        let sealed = try v.seal(Fixture.passportNumber, context: id)
        XCTAssertNil(sealed.range(of: Data(Fixture.passportNumber.utf8)))
        XCTAssertEqual(sealed.first, 1)
        XCTAssertEqual(try v.openString(sealed, context: id), Fixture.passportNumber)
        // A fresh vault over the same key store (an app relaunch) still decrypts.
        XCTAssertEqual(try vault(keys).openString(sealed, context: id), Fixture.passportNumber)
        XCTAssertEqual(keys.data?.count, 32)
    }

    func testCiphertextIsBoundToItsRecord() throws {
        let v = vault(InMemoryKeyStore())
        let sealed = try v.seal("value", context: UUID())
        XCTAssertThrowsError(try v.open(sealed, context: UUID())) { XCTAssertEqual($0 as? VaultError, .corrupted) }
    }

    func testCorruptedCiphertextIsDetected() throws {
        let v = vault(InMemoryKeyStore())
        let id = UUID()
        var sealed = try v.seal("value", context: id)
        sealed[sealed.count - 1] ^= 0xFF
        XCTAssertThrowsError(try v.open(sealed, context: id)) { XCTAssertEqual($0 as? VaultError, .corrupted) }
        XCTAssertThrowsError(try v.open(Data([1, 2, 3]), context: id)) { XCTAssertEqual($0 as? VaultError, .corrupted) }
        XCTAssertThrowsError(try v.open(Data(), context: id)) { XCTAssertEqual($0 as? VaultError, .corrupted) }
    }

    func testMissingKeyIsReportedAndNeverSilentlyReplaced() throws {
        let keys = InMemoryKeyStore()
        _ = try vault(keys).seal("value", context: UUID())
        keys.data = nil  // e.g. Keychain reset
        let v = vault(keys)
        XCTAssertEqual(v.checkAvailability(), .keyMissing)
        XCTAssertThrowsError(try v.seal("other", context: UUID())) { XCTAssertEqual($0 as? VaultError, .keyMissing) }
        XCTAssertNil(keys.data, "a replacement key must not be created while encrypted data may exist")
    }

    func testRealKeychainStore() throws {
        let store = KeychainKeyStore(service: "io.github.jinyangwang27.docwallet.tests", account: UUID().uuidString)
        defer { try? store.delete() }
        XCTAssertNil(try store.load())
        try store.save(Data(repeating: 7, count: 32))
        XCTAssertEqual(try store.load(), Data(repeating: 7, count: 32))
        try store.delete()
        XCTAssertNil(try store.load())
    }
}

final class AuthenticatorTests: XCTestCase {
    func testLAErrorMapping() {
        func map(_ code: LAError.Code) -> AuthError {
            LocalAuthenticator.map(NSError(domain: LAError.errorDomain, code: code.rawValue))
        }
        XCTAssertEqual(map(.userCancel), .cancelled)
        XCTAssertEqual(map(.systemCancel), .cancelled)
        XCTAssertEqual(map(.authenticationFailed), .failed)
        XCTAssertEqual(map(.biometryLockout), .biometryLockout)
        XCTAssertEqual(map(.biometryNotEnrolled), .biometryNotEnrolled)
        XCTAssertEqual(map(.biometryNotAvailable), .biometryUnavailable)
        XCTAssertEqual(map(.passcodeNotSet), .passcodeNotSet)
        XCTAssertEqual(LocalAuthenticator.map(nil), .other)
    }

    func testPasscodeFallbackIsOnlyOfferedWhenBiometricsCannotWork() {
        XCTAssertTrue(AuthError.biometryLockout.allowsPasscodeFallback)
        XCTAssertTrue(AuthError.biometryNotEnrolled.allowsPasscodeFallback)
        XCTAssertFalse(AuthError.cancelled.allowsPasscodeFallback)
        XCTAssertFalse(AuthError.failed.allowsPasscodeFallback)
    }
}

final class ClipboardTests: XCTestCase {
    func testCopyIsLocalOnlyAndExpires() throws {
        let board = FakePasteboard()
        let now = Date(timeIntervalSince1970: 1_000)
        SecureClipboard(pasteboard: board).copy(Fixture.iban, now: now)
        XCTAssertEqual(board.string, Fixture.iban)
        XCTAssertEqual(board.options[.localOnly] as? Bool, true)
        XCTAssertEqual(board.options[.expirationDate] as? Date, now.addingTimeInterval(60))
    }

    func testConfigurableExpiry() {
        let board = FakePasteboard()
        let now = Date()
        SecureClipboard(pasteboard: board, expiry: 120).copy("x", now: now)
        XCTAssertEqual(board.options[.expirationDate] as? Date, now.addingTimeInterval(120))
        XCTAssertEqual(SecureClipboard.defaultExpiry, 60)
    }
}

@MainActor
final class PrivacySessionTests: XCTestCase {
    func testBackgroundLockClearsRevealedValues() {
        let session = PrivacySession()
        let id = UUID()
        session.show("secret", for: id)
        XCTAssertEqual(session.revealed[id], "secret")
        let generation = session.lockGeneration
        session.lock()
        XCTAssertTrue(session.revealed.isEmpty)
        XCTAssertEqual(session.lockGeneration, generation + 1)
    }

    func testPrivacyShieldAlwaysCoversInBackground() {
        XCTAssertTrue(PrivacyShield.shouldCover(phase: .background, isAuthenticating: true), "Face ID pending must not skip the cover")
        XCTAssertTrue(PrivacyShield.shouldCover(phase: .background, isAuthenticating: false))
        XCTAssertTrue(PrivacyShield.shouldCover(phase: .inactive, isAuthenticating: false))
        XCTAssertFalse(PrivacyShield.shouldCover(phase: .inactive, isAuthenticating: true), "no flash over the Face ID prompt")
        XCTAssertFalse(PrivacyShield.shouldCover(phase: .active, isAuthenticating: false))
    }

    func testRelockDecisionForEachAutoLockChoice() {
        for choice in AutoLock.allCases where choice != .immediately {
            XCTAssertFalse(PrivacySession.shouldRelock(awayFor: 0, relockAfter: choice.seconds), "\(choice)")
            XCTAssertFalse(PrivacySession.shouldRelock(awayFor: choice.seconds - 1, relockAfter: choice.seconds), "\(choice)")
            XCTAssertTrue(PrivacySession.shouldRelock(awayFor: choice.seconds, relockAfter: choice.seconds), "\(choice)")
            XCTAssertTrue(PrivacySession.shouldRelock(awayFor: choice.seconds + 3600, relockAfter: choice.seconds), "\(choice)")
            XCTAssertTrue(PrivacySession.shouldRelock(awayFor: -60, relockAfter: choice.seconds), "negative time away fails closed")
            XCTAssertTrue(PrivacySession.shouldRelock(awayFor: .nan, relockAfter: choice.seconds), "unknown time away fails closed")
        }
        XCTAssertTrue(PrivacySession.shouldRelock(awayFor: 0, relockAfter: AutoLock.immediately.seconds))
        XCTAssertTrue(PrivacySession.shouldRelock(awayFor: -60, relockAfter: AutoLock.immediately.seconds))
    }

    func testAutoLockChoicesAndStoredValue() throws {
        XCTAssertEqual(AutoLock.allCases.map(\.seconds), [0, 60, 300, 900])
        XCTAssertEqual(AutoLock.defaultChoice, .fiveMinutes)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AutoLockTests"))
        defaults.removePersistentDomain(forName: "AutoLockTests")
        defer { defaults.removePersistentDomain(forName: "AutoLockTests") }
        XCTAssertEqual(AutoLock.current(in: defaults), .fiveMinutes, "nothing stored: five minutes")
        defaults.set(0, forKey: AutoLock.key)
        XCTAssertEqual(AutoLock.current(in: defaults), .immediately)
        defaults.set(900, forKey: AutoLock.key)
        XCTAssertEqual(AutoLock.current(in: defaults), .fifteenMinutes)
        defaults.set(123, forKey: AutoLock.key)
        XCTAssertEqual(AutoLock.current(in: defaults), .fiveMinutes, "an unknown value falls back to the default")
    }

    @MainActor
    func testImmediateAutoLockLocksOnEnteringBackground() {
        var delay = AutoLock.immediately.seconds
        let session = PrivacySession(relockAfter: { delay })
        session.didUnlock()
        let id = UUID()
        session.show("secret", for: id)
        let start = ContinuousClock.now
        session.didEnterBackground(at: start)
        XCTAssertFalse(session.isUnlocked, "locked before the app is out of sight")
        XCTAssertNil(session.revealed[id])
        session.didBecomeActive(at: start)
        XCTAssertFalse(session.isUnlocked, "an instant return still needs an unlock")

        // A new choice applies on the next trip, without restarting the session.
        session.didUnlock()
        delay = AutoLock.oneMinute.seconds
        session.didEnterBackground(at: start)
        XCTAssertTrue(session.isUnlocked)
        session.didBecomeActive(at: start.advanced(by: .seconds(59)))
        XCTAssertTrue(session.isUnlocked)
        session.didEnterBackground(at: start)
        delay = AutoLock.immediately.seconds  // changed while away (e.g. from another iPad window)
        session.didBecomeActive(at: start.advanced(by: .seconds(1)))
        XCTAssertFalse(session.isUnlocked)
    }

    @MainActor
    func testFifteenMinuteAutoLock() {
        let session = PrivacySession(relockAfter: { AutoLock.fifteenMinutes.seconds })
        session.didUnlock()
        let start = ContinuousClock.now
        session.didEnterBackground(at: start)
        session.didBecomeActive(at: start.advanced(by: .seconds(14 * 60)))
        XCTAssertTrue(session.isUnlocked)
        session.didEnterBackground(at: start)
        session.didBecomeActive(at: start.advanced(by: .seconds(15 * 60)))
        XCTAssertFalse(session.isUnlocked)
    }

    /// Time away is measured on a monotonic clock, and a return that seems to come before the trip relocks.
    @MainActor
    func testTimeAwayThatRunsBackwardsRelocks() {
        let session = PrivacySession(relockAfter: { AutoLock.fiveMinutes.seconds })
        session.didUnlock()
        let start = ContinuousClock.now
        session.didEnterBackground(at: start)
        session.didBecomeActive(at: start.advanced(by: .seconds(-60)))
        XCTAssertFalse(session.isUnlocked, "negative time away must not keep the session")

        // The default arguments read the monotonic clock: a real, short trip keeps the session.
        session.didUnlock()
        session.didEnterBackground()
        session.didBecomeActive()
        XCTAssertTrue(session.isUnlocked)
    }

    func testResetTipsClearsEveryOneTimeTip() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "TipTests"))
        defer { defaults.removePersistentDomain(forName: "TipTests") }
        XCTAssertTrue(AppSettings.oneTimeTipKeys.contains(AppSettings.protectionTipDismissedKey))
        AppSettings.oneTimeTipKeys.forEach { defaults.set(true, forKey: $0) }
        defaults.set(42, forKey: AppSettings.clipboardSecondsKey)
        AppSettings.resetTips(in: defaults)
        for key in AppSettings.oneTimeTipKeys { XCTAssertNil(defaults.object(forKey: key)) }
        XCTAssertEqual(defaults.integer(forKey: AppSettings.clipboardSecondsKey), 42, "other settings are kept")
    }

    func testFeedbackMailHasOnlyVersionsAndTheContactAddress() throws {
        let url = AppLinks.feedbackMail(appVersion: "1.0 (10)", systemVersion: "27.0")
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "mailto")
        XCTAssertEqual(components.path, "jinyang.wang27@outlook.com")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(Set(items.keys), ["subject", "body"])
        XCTAssertEqual(items["subject"], "DocWallet feedback")
        XCTAssertTrue(items["body"]?.contains("DocWallet 1.0 (10) · iOS 27.0") == true)
    }

    func testWebsiteLinks() {
        XCTAssertEqual(AppLinks.page("privacy.html", chinese: false).absoluteString, "https://jinyangwang27.github.io/docwallet/privacy.html")
        XCTAssertEqual(AppLinks.page("support.html", chinese: true).absoluteString, "https://jinyangwang27.github.io/docwallet/zh/support.html")
    }

    @MainActor
    func testUnlockSessionRelocksOnlyAfterTimeAway() {
        let session = PrivacySession(relockAfter: { AutoLock.defaultChoice.seconds })
        let relockAfter = AutoLock.defaultChoice.seconds
        XCTAssertFalse(session.isUnlocked, "every launch starts locked")
        session.hidesValues = true
        session.didUnlock()
        XCTAssertTrue(session.isUnlocked)
        XCTAssertFalse(session.hidesValues, "values show by default after unlocking")

        let id = UUID()
        let start = ContinuousClock.now
        session.show("secret", for: id)
        session.didEnterBackground(at: start)
        XCTAssertNil(session.revealed[id], "plaintext is dropped in the background")
        session.didBecomeActive(at: start.advanced(by: .seconds(relockAfter - 1)))
        XCTAssertTrue(session.isUnlocked, "a quick trip away keeps the session")

        session.didEnterBackground(at: start)
        session.didBecomeActive(at: start.advanced(by: .seconds(relockAfter)))
        XCTAssertFalse(session.isUnlocked)
        XCTAssertTrue(session.hasUnlocked, "screens and drafts stay alive under the lock after a relock")
        session.unlockRequested = true
        session.didUnlock()
        XCTAssertFalse(session.unlockRequested, "a pending auto-prompt is dropped once unlocked")

        // An empty wallet has nothing to protect.
        session.unlockEmptyWallet()
        XCTAssertTrue(session.isUnlocked)
    }
}

final class StoreFileProtectionTests: XCTestCase {
    /// The store's SQLite files end up with complete protection. The simulator doesn't apply protection
    /// classes, so the attribute is only checked on a device; on a simulator the test only checks the call works.
    @MainActor
    func testStoreFilesGetCompleteProtection() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "dw-protection-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let location = DataLocation(root: root)
        try location.prepare()
        let schema = Schema(versionedSchema: DocWalletSchema.self)
        let container = try ModelContainer(
            for: schema, migrationPlan: DocWalletMigrationPlan.self,
            configurations: ModelConfiguration(schema: schema, url: location.store))
        container.mainContext.insert(Holder(name: "Sam Sample"))
        try container.mainContext.save()

        try location.protectStoreFiles()

        let existing = location.storeFiles.filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        XCTAssertFalse(existing.isEmpty)
        #if !targetEnvironment(simulator)
            for file in existing {
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
                XCTAssertEqual(
                    attributes[.protectionKey] as? FileProtectionType, .complete, file.lastPathComponent)
            }
        #endif
    }
}
