import DocWalletCore
import SwiftData
import UIKit
import XCTest

@testable import DocWallet

@MainActor
final class WalletStoreTests: XCTestCase {
    private var wallet: TestWallet!
    private var store: WalletStore { wallet.store }

    override func setUp() async throws {
        wallet = try TestWallet()
    }

    override func tearDown() async throws {
        wallet.cleanUp()
    }

    private func savePassport(withAttachment: Bool = true) throws -> (Holder, WalletDocument) {
        let holder = try store.createHolder(name: "Sam Sample")
        let draft = DocumentDraft(type: .passport, holderID: holder.id, defaultReminderDays: 30)
        draft.set("surname", "ERIKSSON")
        draft.set("document_number", Fixture.passportNumber)
        draft.set("date_of_birth", "1974-08-12")
        draft.set("expiry_date", "2035-04-15")
        draft.set("mrz", Fixture.mrz)
        if withAttachment {
            draft.attachments.append(DraftAttachment(kind: .image, label: "Front", pageCount: 1, newData: Fixture.jpegBytes))
        }
        return (holder, try store.save(draft))
    }

    private func field(_ doc: WalletDocument, _ key: String) -> DocumentField? { doc.fields.first { $0.key == key } }

    // MARK: CRUD and persistence

    func testCreatePersistsAcrossRelaunch() throws {
        let (_, doc) = try savePassport()
        let id = doc.id
        try wallet.reopen()
        let reloaded = try XCTUnwrap(store.document(id: id))
        XCTAssertEqual(reloaded.title, "Passport")
        XCTAssertEqual(reloaded.holder?.name, "Sam Sample")
        XCTAssertEqual(reloaded.expiryDate, "2035-04-15")
        XCTAssertEqual(reloaded.attachments.count, 1)
        XCTAssertEqual(field(reloaded, "surname")?.plainValue, "ERIKSSON")
    }

    func testProtectedValuesAreOnlyStoredEncrypted() throws {
        let (_, doc) = try savePassport()
        let number = try XCTUnwrap(field(doc, "document_number"))
        XCTAssertTrue(number.isProtected)
        XCTAssertNil(number.plainValue)
        let sealed = try XCTUnwrap(number.sealedValue)
        XCTAssertNil(sealed.range(of: Data(Fixture.passportNumber.utf8)))
        XCTAssertTrue(try XCTUnwrap(field(doc, "date_of_birth")).isProtected, "sensitive fields are protected by default")
        XCTAssertFalse(try XCTUnwrap(field(doc, "surname")).isProtected)
        // The expiry date is index metadata and stays readable for reminders.
        XCTAssertFalse(try XCTUnwrap(field(doc, "expiry_date")).isProtected)
    }

    func testNoPlaintextCopyOfProtectedValuesInStoreFiles() throws {
        _ = try savePassport()
        try wallet.reopen()  // flushes and closes the previous container's handles
        let files = try FileManager.default.subpathsOfDirectory(atPath: wallet.root.path)
        for path in files {
            let url = wallet.root.appending(path: path)
            guard let data = try? Data(contentsOf: url) else { continue }
            XCTAssertNil(data.range(of: Data(Fixture.passportNumber.utf8)), "plaintext number found in \(path)")
            XCTAssertNil(data.range(of: Fixture.jpegBytes), "plaintext attachment found in \(path)")
        }
    }

    func testHighlySensitiveFieldsCannotBeUnprotected() throws {
        let holder = try store.createHolder(name: "Sam")
        let draft = DocumentDraft(type: .bankCard, holderID: holder.id, defaultReminderDays: 30)
        draft.set("card_number", Fixture.cardNumber)
        draft.set("iban", Fixture.iban)
        draft.set("card_expiry", "07/31")
        draft.fields[draft.fields.firstIndex { $0.key == "card_number" }!].isProtected = false
        draft.fields[draft.fields.firstIndex { $0.key == "iban" }!].isProtected = false  // IBAN protection is optional
        let doc = try store.save(draft)
        XCTAssertTrue(try XCTUnwrap(field(doc, "card_number")).isProtected)
        XCTAssertEqual(try XCTUnwrap(field(doc, "iban")).plainValue, Fixture.iban)
        XCTAssertEqual(doc.expiryDate, "2031-07-31")
    }

    func testEditUpdatesFieldsAndAttachments() async throws {
        let (_, doc) = try savePassport()
        let originalAttachment = try XCTUnwrap(doc.attachments.first?.id)
        let draft = try await store.editableDraft(for: doc)
        XCTAssertEqual(wallet.auth.calls.count, 1, "editing protected values authenticates")
        XCTAssertEqual(draft.fields.first { $0.key == "document_number" }?.value, Fixture.passportNumber)
        draft.set("document_number", "X0000001")
        draft.set("surname", "")
        draft.title = "Old passport"
        draft.attachments.removeAll()
        draft.attachments.append(DraftAttachment(kind: .pdf, label: "Scan", pageCount: 2, newData: Data("pdf".utf8)))
        draft.addCustomField()
        draft.fields[draft.fields.count - 1].label = "Locker"
        draft.fields[draft.fields.count - 1].value = "42"
        try store.save(draft)

        XCTAssertEqual(doc.title, "Old passport")
        XCTAssertNil(field(doc, "surname"), "cleared fields are removed")
        let value1 = try await store.revealValue(of: XCTUnwrap(field(doc, "document_number")))
        XCTAssertEqual(value1, "X0000001")
        XCTAssertEqual(doc.attachments.map(\.label), ["Scan"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: wallet.location.attachments.appending(path: "\(originalAttachment.uuidString).dwenc").path))
        let custom = try XCTUnwrap(doc.fields.first { $0.isCustom })
        XCTAssertTrue(custom.isProtected)
        XCTAssertEqual(custom.label, "Locker")
    }

    func testCardSecurityCodeFieldsAreRejected() throws {
        let holder = try store.createHolder(name: "Sam")
        let draft = DocumentDraft(type: .bankCard, holderID: holder.id, defaultReminderDays: nil)
        draft.addCustomField()
        draft.fields[draft.fields.count - 1].label = "CVV"
        draft.fields[draft.fields.count - 1].value = "123"
        XCTAssertFalse(draft.canSave)
        XCTAssertThrowsError(try store.save(draft)) { XCTAssertEqual($0 as? StoreError, .forbiddenField) }
        XCTAssertTrue(try wallet.container.mainContext.fetch(FetchDescriptor<WalletDocument>()).isEmpty)
    }

    func testDeleteDocumentRemovesEncryptedAttachments() throws {
        let (_, doc) = try savePassport()
        let attachmentID = try XCTUnwrap(doc.attachments.first?.id)
        let file = wallet.location.attachments.appending(path: "\(attachmentID.uuidString).dwenc")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let docID = doc.id
        try store.delete(doc)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(try store.document(id: docID))
        XCTAssertTrue(try wallet.container.mainContext.fetch(FetchDescriptor<DocumentField>()).isEmpty)
        XCTAssertEqual(wallet.reminders.cancelled, [docID])
    }

    func testDeleteHolderCascades() throws {
        let (holder, doc) = try savePassport()
        let attachmentID = try XCTUnwrap(doc.attachments.first?.id)
        try store.deleteHolder(holder)
        XCTAssertTrue(try wallet.container.mainContext.fetch(FetchDescriptor<WalletDocument>()).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: wallet.location.attachments.appending(path: "\(attachmentID.uuidString).dwenc").path))
    }

    func testProposedHolderIsCreatedOnlyBySavingTheDocument() throws {
        let draft = DocumentDraft(type: .passport, holderID: nil, defaultReminderDays: 30)
        draft.set("given_names", "ANNA MARIA")
        draft.set("surname", "ERIKSSON")
        draft.proposesNewHolder = true
        draft.set("document_number", Fixture.passportNumber)
        let doc = try store.save(draft)
        XCTAssertEqual(try store.holders().map(\.name), ["Anna Maria Eriksson"])
        XCTAssertEqual(doc.holder?.name, "Anna Maria Eriksson")

        // A save that fails part-way (no key to seal the number) rolls the new person back too.
        wallet.keyStore.data = nil
        try wallet.reopen()
        let failing = DocumentDraft(type: .passport, holderID: nil, defaultReminderDays: 30)
        failing.set("given_names", "ERIK")
        failing.set("surname", "ERIKSSON")
        failing.proposesNewHolder = true
        failing.set("document_number", "X0000000")
        XCTAssertThrowsError(try store.save(failing)) { XCTAssertEqual($0 as? VaultError, .keyMissing) }
        XCTAssertEqual(try store.holders().map(\.name), ["Anna Maria Eriksson"])
    }

    func testMergeHolderMovesDocumentsAndKeepsNames() async throws {
        let (sam, doc) = try savePassport()
        let attachmentID = try XCTUnwrap(doc.attachments.first?.id)
        let target = try store.createHolder(name: "萨姆")
        try store.updateHolder(target, name: "萨姆", notes: "Me", aliases: ["Sammy"])
        try store.updateHolder(sam, name: "Sam Sample", notes: "Old profile")
        try store.mergeHolder(sam, into: target)
        let (docID, targetID) = (doc.id, target.id)

        try wallet.reopen()
        let holders = try store.holders()
        XCTAssertEqual(holders.map(\.name), ["萨姆"])
        XCTAssertEqual(holders[0].aliases, ["Sammy", "Sam Sample"])
        XCTAssertEqual(holders[0].notes, "Me\nOld profile", "the other person's notes are kept")
        XCTAssertEqual(try store.document(id: docID)?.holder?.id, targetID)
        XCTAssertTrue(FileManager.default.fileExists(atPath: wallet.location.attachments.appending(path: "\(attachmentID.uuidString).dwenc").path))
        XCTAssertTrue(wallet.reminders.cancelled.isEmpty)

        // Other names survive a backup.
        let backup = try await store.exportBackup(password: "correct horse")
        let other = try TestWallet()
        defer { other.cleanUp() }
        _ = try other.store.importBackup(backup, password: "correct horse")
        XCTAssertEqual(try other.store.holders().first?.aliases, ["Sammy", "Sam Sample"])
    }

    func testRemindersFollowExpiry() throws {
        let (_, doc) = try savePassport()
        XCTAssertEqual(wallet.reminders.updated.last, ReminderInfo(documentID: doc.id, title: "Passport", expiryDate: "2035-04-15", daysBefore: 30))
    }

    // MARK: Protected access

    func testRevealAndCopyAuthenticateEveryTime() async throws {
        let (_, doc) = try savePassport()
        let number = try XCTUnwrap(field(doc, "document_number"))
        let value2 = try await store.revealValue(of: number)
        XCTAssertEqual(value2, Fixture.passportNumber)
        let value3 = try await store.revealValue(of: number)
        XCTAssertEqual(value3, Fixture.passportNumber)
        let board = FakePasteboard()
        try await store.copyValue(of: number, to: SecureClipboard(pasteboard: board))
        XCTAssertEqual(board.string, Fixture.passportNumber)
        XCTAssertEqual(wallet.auth.calls, [.biometrics, .biometrics, .biometrics], "no session reuse")
    }

    func testCancelledAuthenticationReleasesNothing() async throws {
        let (_, doc) = try savePassport()
        wallet.auth.error = .cancelled
        let number = try XCTUnwrap(field(doc, "document_number"))
        let board = FakePasteboard()
        await assertThrows(AuthError.cancelled) { _ = try await self.store.revealValue(of: number) }
        await assertThrows(AuthError.cancelled) { try await self.store.copyValue(of: number, to: SecureClipboard(pasteboard: board)) }
        await assertThrows(AuthError.cancelled) { _ = try await self.store.attachmentData(doc.attachments[0]) }
        await assertThrows(AuthError.cancelled) { _ = try await self.store.editableDraft(for: doc) }
        await assertThrows(AuthError.cancelled) { _ = try await self.store.exportBackup(password: "long enough") }
        XCTAssertEqual(board.writes, 0)
    }

    func testFailedAuthenticationAndLockoutReleaseNothing() async throws {
        let (_, doc) = try savePassport()
        let number = try XCTUnwrap(field(doc, "document_number"))
        for error in [AuthError.failed, .biometryLockout, .biometryNotEnrolled] {
            wallet.auth.error = error
            await assertThrows(error) { _ = try await self.store.revealValue(of: number) }
        }
        // Passcode is a separate, explicit method.
        wallet.auth.error = nil
        let value4 = try await store.revealValue(of: number, method: .deviceOwner)
        XCTAssertEqual(value4, Fixture.passportNumber)
        XCTAssertEqual(wallet.auth.calls.last, .deviceOwner)
    }

    func testPublicFieldsCopyWithoutAuthentication() async throws {
        let (_, doc) = try savePassport()
        let board = FakePasteboard()
        try await store.copyValue(of: XCTUnwrap(field(doc, "surname")), to: SecureClipboard(pasteboard: board))
        XCTAssertEqual(board.string, "ERIKSSON")
        XCTAssertTrue(wallet.auth.calls.isEmpty)
    }

    func testAttachmentRoundTripAndFailures() async throws {
        let (_, doc) = try savePassport()
        let attachment = doc.attachments[0]
        let value5 = try await store.attachmentData(attachment)
        XCTAssertEqual(value5, Fixture.jpegBytes)

        let file = wallet.location.attachments.appending(path: "\(attachment.id.uuidString).dwenc")
        var bytes = try Data(contentsOf: file)
        bytes[bytes.count / 2] ^= 0x01
        try bytes.write(to: file)
        await assertThrows(VaultError.corrupted) { _ = try await self.store.attachmentData(attachment) }

        try FileManager.default.removeItem(at: file)
        XCTAssertFalse(store.attachmentFileExists(attachment))
        await assertThrows(AttachmentError.missing) { _ = try await self.store.attachmentData(attachment) }
        // The document itself is untouched until the user removes the attachment.
        XCTAssertEqual(doc.attachments.count, 1)
        try store.deleteAttachment(attachment)
        XCTAssertTrue(doc.attachments.isEmpty)
    }

    func testMissingKeyAfterRelaunch() async throws {
        let (_, doc) = try savePassport()
        let id = doc.id
        wallet.keyStore.data = nil
        try wallet.reopen()
        XCTAssertEqual(store.vaultProblem(), .keyMissing)
        let reloaded = try XCTUnwrap(store.document(id: id), "data is never deleted automatically")
        await assertThrows(VaultError.keyMissing) {
            _ = try await self.store.revealValue(of: XCTUnwrap(reloaded.fields.first { $0.key == "document_number" }))
        }
    }

    func testFailedSaveLeavesNoPartialChangesOrFiles() throws {
        _ = try savePassport()
        wallet.keyStore.data = nil
        try wallet.reopen()
        let holder = try XCTUnwrap(store.holders().first)
        let draft = DocumentDraft(type: .nationalId, holderID: holder.id, defaultReminderDays: nil)
        draft.set("document_number", "ID000000")
        draft.attachments.append(DraftAttachment(kind: .image, label: "Front", pageCount: 1, newData: Fixture.jpegBytes))
        XCTAssertThrowsError(try store.save(draft)) { XCTAssertEqual($0 as? VaultError, .keyMissing) }
        XCTAssertEqual(try wallet.container.mainContext.fetch(FetchDescriptor<WalletDocument>()).count, 1)
        let files = try FileManager.default.contentsOfDirectory(atPath: wallet.location.attachments.path)
        XCTAssertEqual(files.count, 1, "only the original passport attachment remains")
    }

    // MARK: Backup

    func testEncryptedBackupRoundTrip() async throws {
        let (_, doc) = try savePassport()
        let backup = try await store.exportBackup(password: "correct horse")
        XCTAssertNil(backup.range(of: Data(Fixture.passportNumber.utf8)))
        XCTAssertNil(backup.range(of: Fixture.jpegBytes))

        let other = try TestWallet()
        defer { other.cleanUp() }
        XCTAssertThrowsError(try other.store.importBackup(backup, password: "wrong password")) {
            XCTAssertEqual($0 as? BackupError, .wrongPasswordOrCorrupted)
        }
        let counts = try other.store.importBackup(backup, password: "correct horse")
        XCTAssertEqual(counts.holders, 1)
        XCTAssertEqual(counts.documents, 1)
        let restored = try XCTUnwrap(other.store.document(id: doc.id))
        let number = try XCTUnwrap(restored.fields.first { $0.key == "document_number" })
        XCTAssertTrue(number.isProtected)
        let value6 = try await other.store.revealValue(of: number)
        XCTAssertEqual(value6, Fixture.passportNumber)
        let value7 = try await other.store.attachmentData(restored.attachments[0])
        XCTAssertEqual(value7, Fixture.jpegBytes)
        // Importing again skips existing records instead of duplicating or overwriting them.
        XCTAssertEqual(try other.store.importBackup(backup, password: "correct horse").documents, 0)
    }

    /// Builds a backup file directly, as an untrusted third party could.
    private func craftedBackup(fields: [FieldDto], attachments: [(AttachmentDto, Data)]) throws -> Data {
        let person = PersonDto(id: UUID().uuidString, displayName: "Sam", notes: nil, aliases: [])
        let doc = DocumentDto(
            id: UUID().uuidString, documentType: .bankCard, holderId: person.id, title: "Card",
            issueDate: nil, expiryDate: nil, reminderDays: nil, notes: nil, fields: fields,
            attachments: attachments.map(\.0), lifecycle: Lifecycle(createdAt: 0, updatedAt: 0))
        let json = try encodeWallet(wallet: WalletDto(schemaVersion: 1, people: [person], documents: [doc]))
        let files = Dictionary(uniqueKeysWithValues: attachments.map { (UUID(uuidString: $0.0.id)!, $0.1) })
        return try BackupFile.seal(walletJSON: json, attachments: files, password: "password1", iterations: 1_000)
    }

    func testRestoreDropsCardSecurityCodesAndKeepsPDFPageCount() throws {
        let pdf = NSMutableData()
        UIGraphicsBeginPDFContextToData(pdf, CGRect(x: 0, y: 0, width: 100, height: 100), nil)
        UIGraphicsBeginPDFPage()
        UIGraphicsBeginPDFPage()
        UIGraphicsBeginPDFPage()
        UIGraphicsEndPDFContext()
        let backup = try craftedBackup(
            fields: [
                FieldDto(key: "custom", label: "CVV", kind: .text, sensitivity: .sensitive, protected: true, value: "123"),
                FieldDto(key: "bank_name", label: "Bank", kind: .text, sensitivity: .public, protected: false, value: "Example"),
            ],
            attachments: [(AttachmentDto(id: UUID().uuidString, kind: .pdf, label: "Statement"), pdf as Data)])
        XCTAssertEqual(try store.importBackup(backup, password: "password1").documents, 1)
        let doc = try XCTUnwrap(wallet.container.mainContext.fetch(FetchDescriptor<WalletDocument>()).first)
        XCTAssertEqual(doc.fields.map(\.key), ["bank_name"], "CVV field must not be restored")
        XCTAssertEqual(doc.attachments.first?.pageCount, 3)
    }

    func testRestoreCannotDowngradeTemplateSensitivity() throws {
        let backup = try craftedBackup(
            fields: [FieldDto(key: "card_number", label: "Card number", kind: .cardNumber, sensitivity: .public, protected: false, value: Fixture.cardNumber)],
            attachments: [])
        _ = try store.importBackup(backup, password: "password1")
        let field = try XCTUnwrap(wallet.container.mainContext.fetch(FetchDescriptor<DocumentField>()).first)
        XCTAssertEqual(field.sensitivity, .highlySensitive)
        XCTAssertTrue(field.isProtected)
        XCTAssertNil(field.plainValue, "card number must not be stored in plaintext")
    }

    func testFailedRestoreIsAtomic() async throws {
        _ = try savePassport()
        let backup = try await store.exportBackup(password: "correct horse")
        let other = try TestWallet()
        defer { other.cleanUp() }
        // Make attachment writes fail partway through the restore.
        try FileManager.default.removeItem(at: other.location.attachments)
        XCTAssertThrowsError(try other.store.importBackup(backup, password: "correct horse"))
        XCTAssertTrue(try other.store.holders().isEmpty, "no holders committed")
        XCTAssertTrue(try other.container.mainContext.fetch(FetchDescriptor<WalletDocument>()).isEmpty)
        XCTAssertTrue(try other.container.mainContext.fetch(FetchDescriptor<DocumentField>()).isEmpty)
        // A retry after the problem is fixed restores everything, with its attachment.
        try other.location.prepare()
        XCTAssertEqual(try other.store.importBackup(backup, password: "correct horse").documents, 1)
        let restored = try XCTUnwrap(other.container.mainContext.fetch(FetchDescriptor<WalletDocument>()).first)
        XCTAssertTrue(other.store.attachmentFileExists(restored.attachments[0]))
    }

    func testEraseEverything() throws {
        _ = try savePassport()
        try store.eraseEverything()
        XCTAssertTrue(try store.holders().isEmpty)
        XCTAssertNil(wallet.keyStore.data)
        XCTAssertNil(store.vaultProblem(), "a fresh key is created after an explicit erase")
    }

    private func assertThrows<E: Error & Equatable>(
        _ expected: E, file: StaticString = #filePath, line: UInt = #line, _ body: @escaping () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? E, expected, file: file, line: line)
        }
    }
}
