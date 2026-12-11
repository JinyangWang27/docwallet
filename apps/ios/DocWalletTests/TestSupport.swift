import SwiftData
import UIKit
import XCTest

@testable import DocWallet

/// Fake biometrics for unit tests only.
final class FakeAuthenticator: Authenticating {
    var error: AuthError?
    private(set) var calls: [AuthMethod] = []

    init(error: AuthError? = nil) { self.error = error }

    func authenticate(reason: String, method: AuthMethod) async throws {
        calls.append(method)
        if let error { throw error }
    }
}

final class FakePasteboard: PasteboardWriting {
    var items: [[String: Any]] = []
    var options: [UIPasteboard.OptionsKey: Any] = [:]
    var writes = 0

    func setItems(_ items: [[String: Any]], options: [UIPasteboard.OptionsKey: Any]) {
        self.items = items
        self.options = options
        writes += 1
    }

    var string: String? { items.first?.values.first as? String }
}

@MainActor
final class RecordingReminders: ReminderScheduling {
    var updated: [ReminderInfo] = []
    var cancelled: [UUID] = []
    func update(_ info: ReminderInfo) { updated.append(info) }
    func cancel(documentID: UUID) { cancelled.append(documentID) }
}

/// An on-disk wallet in a temporary directory, so persistence is exercised for real.
@MainActor
final class TestWallet {
    let root: URL
    let keyStore: InMemoryKeyStore
    let auth: FakeAuthenticator
    let reminders = RecordingReminders()
    private(set) var container: ModelContainer!
    private(set) var store: WalletStore!

    init(root: URL? = nil, keyStore: InMemoryKeyStore = InMemoryKeyStore(), auth: FakeAuthenticator = FakeAuthenticator()) throws {
        self.root = root ?? FileManager.default.temporaryDirectory.appending(path: "dw-tests-\(UUID().uuidString)")
        self.keyStore = keyStore
        self.auth = auth
        try reopen()
    }

    var location: DataLocation { DataLocation(root: root) }

    /// Simulates an app relaunch: a brand-new container and store over the same files and key.
    func reopen() throws {
        try location.prepare()
        let schema = Schema(versionedSchema: DocWalletSchema.self)
        container = try ModelContainer(
            for: schema, migrationPlan: DocWalletMigrationPlan.self,
            configurations: ModelConfiguration(schema: schema, url: location.store))
        store = WalletStore(
            context: container.mainContext,
            vault: Vault(keyStore: keyStore, markerURL: location.vaultMarker),
            attachmentsDirectory: location.attachments, authenticator: auth, privacy: PrivacySession(relockAfter: { AutoLock.defaultChoice.seconds }),
            reminders: reminders)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    /// A second wallet's own person and passport, for backups that come from somewhere else.
    func savePassportForBackup() throws -> WalletDocument {
        let holder = try store.createHolder(name: "Alex Example")
        let draft = DocumentDraft(type: .passport, holderID: holder.id, defaultReminderDays: 30)
        draft.set("document_number", "X0000000")
        draft.set("expiry_date", "2036-01-01")
        return try store.save(draft)
    }
}

extension WalletStore {
    /// A value as the app releases it without displaying it: through copy, which authenticates for the action
    /// unless the session is unlocked.
    func copiedValue(of field: DocumentField, method: AuthMethod = .biometrics) async throws -> String {
        let board = FakePasteboard()
        try await copyValue(of: field, to: SecureClipboard(pasteboard: board), method: method)
        return board.string ?? ""
    }
}

extension DocumentDraft {
    func set(_ key: String, _ value: String) {
        guard let i = fields.firstIndex(where: { $0.key == key }) else { return XCTFail("no field \(key)") }
        fields[i].value = value
    }
}

/// Synthetic values only (ICAO 9303 specimen "Utopia" data and test card numbers).
enum Fixture {
    static let passportNumber = "L898902C3"
    static let mrz = "P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<<<<\nL898902C36UTO7408122F1204159ZE184226B<<<<<10"
    static let cardNumber = "4111111111111111"
    static let iban = "DE89370400440532013000"
    static let jpegBytes = Data("synthetic-attachment-bytes-for-tests".utf8)
}
