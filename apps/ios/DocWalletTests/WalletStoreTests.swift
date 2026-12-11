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
        UserDefaults.standard.removeObject(forKey: AppSettings.lastBackupKey)
        UserDefaults.standard.removeObject(forKey: AppSettings.restoredSinceBackupKey)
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

    // MARK: Cards

    /// Degrees of one holder are told apart on their cards by qualification and school, never by a value the
    /// user protected.
    func testCardDetailShowsUnprotectedValuesThatTellDocumentsApart() throws {
        let holder = try store.createHolder(name: "Sam Sample")
        let draft = DocumentDraft(type: .degree, holderID: holder.id, defaultReminderDays: nil)
        draft.set("qualification", "Bachelor of Engineering")
        draft.set("institution", "University of Example")
        let degree = try store.save(draft)
        XCTAssertEqual(
            DocumentCard(document: degree).detail, "Bachelor of Engineering · University of Example")

        let protected = DocumentDraft(type: .degree, holderID: holder.id, defaultReminderDays: nil)
        protected.set("qualification", "Master of Science")
        protected.set("institution", "Example Institute")
        let i = try XCTUnwrap(protected.fields.firstIndex { $0.key == "institution" })
        protected.fields[i].isProtected = true
        XCTAssertEqual(DocumentCard(document: try store.save(protected)).detail, "Master of Science")

        // Two degrees from one school differ by their subject.
        let major = DocumentDraft(type: .degree, holderID: holder.id, defaultReminderDays: nil)
        major.set("qualification", "Bachelor of Arts")
        major.set("field_of_study", "History")
        major.set("institution", "University of Example")
        XCTAssertEqual(
            DocumentCard(document: try store.save(major)).detail, "Bachelor of Arts · History · University of Example")

        // Nothing to add: no detail line, and a passport has none.
        let empty = DocumentDraft(type: .degree, holderID: holder.id, defaultReminderDays: nil)
        XCTAssertNil(DocumentCard(document: try store.save(empty)).detail)
        let (_, passport) = try savePassport(withAttachment: false)
        XCTAssertNil(DocumentCard(document: passport).detail)
    }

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
        let backup = try await store.exportBackup(password: "correct horse").data
        let other = try TestWallet()
        defer { other.cleanUp() }
        _ = try await other.store.importBackup(backup, password: "correct horse")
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

    func testUnlockedSessionNeedsNoPerActionPromptsButBackupStillAsks() async throws {
        let (_, doc) = try savePassport()
        try await store.unlock()
        XCTAssertTrue(store.privacy.isUnlocked)
        XCTAssertEqual(wallet.auth.calls, [.biometrics], "one prompt to unlock")

        let number = try XCTUnwrap(field(doc, "document_number"))
        let revealed = try await store.revealValue(of: number)
        XCTAssertEqual(revealed, Fixture.passportNumber)
        let board = FakePasteboard()
        try await store.copyValue(of: number, to: SecureClipboard(pasteboard: board))
        XCTAssertEqual(board.string, Fixture.passportNumber)
        _ = try await store.attachmentData(doc.attachments[0])
        _ = try await store.editableDraft(for: doc)
        XCTAssertEqual(wallet.auth.calls.count, 1, "no prompts while unlocked")

        _ = try await store.exportBackup(password: "correct horse")
        XCTAssertEqual(wallet.auth.calls.count, 2, "a backup releases everything, so it always asks")

        // Display never prompts: it only works while unlocked.
        XCTAssertEqual(try store.unlockedValue(of: number), Fixture.passportNumber)

        // Locking again restores per-action prompts, and display refuses instead of prompting.
        store.privacy.relock()
        XCTAssertThrowsError(try store.unlockedValue(of: number))
        XCTAssertEqual(wallet.auth.calls.count, 2)
        _ = try await store.revealValue(of: number)
        XCTAssertEqual(wallet.auth.calls.count, 3)
    }

    func testFailedUnlockStaysLocked() async throws {
        _ = try savePassport()
        for error in [AuthError.cancelled, .failed, .biometryLockout] {
            wallet.auth.error = error
            await assertThrows(error) { try await self.store.unlock() }
            XCTAssertFalse(store.privacy.isUnlocked)
        }
        // The passcode route is a separate, explicit choice.
        wallet.auth.error = nil
        try await store.unlock(method: .deviceOwner)
        XCTAssertEqual(wallet.auth.calls.last, .deviceOwner)
        XCTAssertTrue(store.privacy.isUnlocked)
    }

    func testExportContentIncludesProtectedValuesAndCountsMissingFiles() async throws {
        let (_, doc) = try savePassport()
        try await store.unlock()
        var content = try await store.exportContent(for: doc)
        XCTAssertEqual(wallet.auth.calls.count, 1, "no extra prompt while unlocked")
        XCTAssertEqual(content.holderName, "Sam Sample")
        XCTAssertTrue(content.rows.contains { $0.value == Fixture.passportNumber }, "protected values are exported")
        XCTAssertTrue(content.rows.contains { $0.value == "ERIKSSON" })
        XCTAssertEqual(content.rows.first?.value, ISODay.display("2035-04-15"), "validity comes first")
        XCTAssertEqual(content.attachments.map(\.data), [Fixture.jpegBytes])

        let file = wallet.location.attachments.appending(path: "\(doc.attachments[0].id.uuidString).dwenc")
        try FileManager.default.removeItem(at: file)
        content = try await store.exportContent(for: doc)
        XCTAssertTrue(content.attachments.isEmpty)
        XCTAssertEqual(content.skippedAttachments, 1)

        // A damaged file or value is left out and counted too, instead of failing the export.
        try Data("garbage".utf8).write(to: file)
        let damaged = try XCTUnwrap(field(doc, "document_number"))
        damaged.sealedValue = Data("garbage".utf8)
        try wallet.container.mainContext.save()
        content = try await store.exportContent(for: doc)
        XCTAssertEqual(content.skippedAttachments, 1)
        XCTAssertEqual(content.skippedFields, 1)
        XCTAssertFalse(content.rows.contains { $0.value == Fixture.passportNumber })
        XCTAssertTrue(content.rows.contains { $0.value == "ERIKSSON" })
    }

    func testExportContentWhileLockedAuthenticatesAndCancelReleasesNothing() async throws {
        let (_, doc) = try savePassport()
        wallet.auth.error = .cancelled
        await assertThrows(AuthError.cancelled) { _ = try await self.store.exportContent(for: doc) }
        wallet.auth.error = nil
        _ = try await store.exportContent(for: doc)
        XCTAssertEqual(wallet.auth.calls.count, 2, "locked: one prompt per export")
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
        let backup = try await store.exportBackup(password: "correct horse").data
        XCTAssertNil(backup.range(of: Data(Fixture.passportNumber.utf8)))
        XCTAssertNil(backup.range(of: Fixture.jpegBytes))

        let other = try TestWallet()
        defer { other.cleanUp() }
        await assertThrows(BackupError.wrongPasswordOrCorrupted) {
            _ = try await other.store.importBackup(backup, password: "wrong password")
        }
        let counts = try await other.store.importBackup(backup, password: "correct horse")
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
        let again = try await other.store.importBackup(backup, password: "correct horse")
        XCTAssertEqual(again.documents, 0)
    }

    /// The education and clearance types keep their type and their numbers' protection through a backup.
    func testNewTypesRoundTripThroughBackup() async throws {
        let holder = try store.createHolder(name: "Sam Sample")
        var ids: [DocumentType: UUID] = [:]
        for (type, key, number) in [
            (DocumentType.degree, "certificate_number", "UOE-2019-04512"),
            (.policeClearance, "certificate_number", "PCC-2026-778812"),
            (.professionalLicence, "document_number", "MC-7712345"),
        ] {
            let draft = DocumentDraft(
                type: type, holderID: holder.id, defaultReminderDays: AppSettings.defaultReminderDays(for: type))
            draft.set(key, number)
            if type.template.expiryDateKey != nil { draft.set("expiry_date", "2027-03-01") }
            ids[type] = try store.save(draft).id
        }
        let backup = try await store.exportBackup(password: "correct horse").data
        let other = try TestWallet()
        defer { other.cleanUp() }
        let counts = try await other.store.importBackup(backup, password: "correct horse")
        XCTAssertEqual(counts.documents, 3)

        let degree = try XCTUnwrap(other.store.document(id: ids[.degree]!))
        XCTAssertEqual(degree.type, .degree)
        XCTAssertNil(degree.reminderDays)
        let degreeNumber = try XCTUnwrap(degree.fields.first { $0.key == "certificate_number" })
        XCTAssertFalse(degreeNumber.isProtected)
        XCTAssertEqual(degreeNumber.plainValue, "UOE-2019-04512")

        let clearance = try XCTUnwrap(other.store.document(id: ids[.policeClearance]!))
        XCTAssertEqual(clearance.type, .policeClearance)
        XCTAssertEqual(clearance.expiryDate, "2027-03-01")
        XCTAssertEqual(clearance.reminderDays, 30)
        let reference = try XCTUnwrap(clearance.fields.first { $0.key == "certificate_number" })
        XCTAssertTrue(reference.isProtected, "a clearance's number is protected by default")
        XCTAssertNil(reference.plainValue)

        let licence = try XCTUnwrap(other.store.document(id: ids[.professionalLicence]!))
        XCTAssertEqual(licence.type, .professionalLicence)
        XCTAssertEqual(licence.reminderDays, 90)
        XCTAssertEqual(licence.fields.first { $0.key == "document_number" }?.plainValue, "MC-7712345")
    }

    /// Builds a backup file directly, as an untrusted third party could.
    private func craftedBackup(fields: [FieldDto], attachments: [(AttachmentDto, Data)]) throws -> Data {
        let person = PersonDto(id: UUID().uuidString, displayName: "Sam", notes: nil, aliases: [])
        let id = UUID().uuidString
        let doc = DocumentDto(
            id: id, documentType: .bankCard, holderId: person.id, title: "Card",
            issueDate: nil, expiryDate: nil, reminderDays: nil, notes: nil, fields: fields,
            versions: [legacyVersion(documentId: id, attachments: attachments.map(\.0))],
            lifecycle: Lifecycle(createdAt: 0, updatedAt: 0))
        let json = try encodeWallet(wallet: WalletDto(schemaVersion: walletSchemaVersion(), people: [person], documents: [doc]))
        let files = Dictionary(uniqueKeysWithValues: attachments.map { (UUID(uuidString: $0.0.id)!, $0.1) })
        return try BackupFile.seal(walletJSON: json, attachments: files, password: "password1", iterations: 1_000)
    }

    func testRestoreDropsCardSecurityCodesAndKeepsPDFPageCount() async throws {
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
        let counts = try await store.importBackup(backup, password: "password1")
        XCTAssertEqual(counts.documents, 1)
        let doc = try XCTUnwrap(wallet.container.mainContext.fetch(FetchDescriptor<WalletDocument>()).first)
        XCTAssertEqual(doc.fields.map(\.key), ["bank_name"], "CVV field must not be restored")
        XCTAssertEqual(doc.attachments.first?.pageCount, 3)
    }

    func testRestoreCannotDowngradeTemplateSensitivity() async throws {
        let backup = try craftedBackup(
            fields: [FieldDto(key: "card_number", label: "Card number", kind: .cardNumber, sensitivity: .public, protected: false, value: Fixture.cardNumber)],
            attachments: [])
        _ = try await store.importBackup(backup, password: "password1")
        let field = try XCTUnwrap(wallet.container.mainContext.fetch(FetchDescriptor<DocumentField>()).first)
        XCTAssertEqual(field.sensitivity, .highlySensitive)
        XCTAssertTrue(field.isProtected)
        XCTAssertNil(field.plainValue, "card number must not be stored in plaintext")
    }

    func testFailedRestoreIsAtomic() async throws {
        _ = try savePassport()
        let backup = try await store.exportBackup(password: "correct horse").data
        let other = try TestWallet()
        defer { other.cleanUp() }
        // Make attachment writes fail partway through the restore.
        try FileManager.default.removeItem(at: other.location.attachments)
        do {
            _ = try await other.store.importBackup(backup, password: "correct horse")
            XCTFail("the restore must fail while attachments can't be written")
        } catch {}
        XCTAssertTrue(try other.store.holders().isEmpty, "no holders committed")
        XCTAssertTrue(try other.container.mainContext.fetch(FetchDescriptor<WalletDocument>()).isEmpty)
        XCTAssertTrue(try other.container.mainContext.fetch(FetchDescriptor<DocumentField>()).isEmpty)
        // A retry after the problem is fixed restores everything, with its attachment.
        try other.location.prepare()
        let retried = try await other.store.importBackup(backup, password: "correct horse")
        XCTAssertEqual(retried.documents, 1)
        let restored = try XCTUnwrap(other.container.mainContext.fetch(FetchDescriptor<WalletDocument>()).first)
        XCTAssertTrue(other.store.attachmentFileExists(restored.attachments[0]))
    }

    func testBackupReportsAttachmentsWithMissingFiles() async throws {
        let (_, doc) = try savePassport()
        let complete = try await store.exportBackup(password: "correct horse")
        XCTAssertEqual(complete.skippedAttachments, 0)
        XCTAssertEqual(complete.skippedFields, 0)
        let file = wallet.location.attachments.appending(path: "\(doc.attachments[0].id.uuidString).dwenc")
        try FileManager.default.removeItem(at: file)
        let partial = try await store.exportBackup(password: "correct horse")
        XCTAssertEqual(partial.skippedAttachments, 1, "a silently incomplete backup would be a false comfort")
    }

    /// One damaged attachment file or field value must not block the only recovery path: it is left out and
    /// counted, and everything else is backed up.
    func testBackupSkipsAndCountsDamagedAttachmentsAndFields() async throws {
        let (_, doc) = try savePassport()
        let file = wallet.location.attachments.appending(path: "\(doc.attachments[0].id.uuidString).dwenc")
        try Data("garbage".utf8).write(to: file)
        let damaged = try XCTUnwrap(field(doc, "document_number"))
        damaged.sealedValue = Data("garbage".utf8)
        try wallet.container.mainContext.save()

        let backup = try await store.exportBackup(password: "correct horse")
        XCTAssertEqual(backup.skippedAttachments, 1)
        XCTAssertEqual(backup.skippedFields, 1)
        let message = try XCTUnwrap(ExportSkips.message(attachments: backup.skippedAttachments, fields: backup.skippedFields))
        XCTAssertFalse(message.contains(Fixture.passportNumber), "counts only, never values")
        XCTAssertNil(ExportSkips.message(attachments: 0, fields: 0))

        let other = try TestWallet()
        defer { other.cleanUp() }
        _ = try await other.store.importBackup(backup.data, password: "correct horse")
        let restored = try XCTUnwrap(other.store.document(id: doc.id))
        XCTAssertNil(restored.fields.first { $0.key == "document_number" })
        XCTAssertEqual(restored.fields.first { $0.key == "surname" }?.plainValue, "ERIKSSON")
        XCTAssertTrue(restored.attachments.isEmpty)

        // A missing key is not a damaged item: the export fails instead of leaving everything out.
        wallet.keyStore.data = nil
        try wallet.reopen()
        await assertThrows(VaultError.keyMissing) { _ = try await self.store.exportBackup(password: "correct horse") }
    }

    func testChangesSinceLastBackupAreCounted() throws {
        let before = Date.now.addingTimeInterval(-60)
        _ = try savePassport()
        XCTAssertEqual(try store.documentsChanged(since: before), 1)
        XCTAssertEqual(try store.documentsChanged(since: .now.addingTimeInterval(60)), 0)
    }

    /// Restored documents keep their old modification dates, but the last backup still lacks them.
    func testDocumentsRestoredAfterABackupCountAsChanges() async throws {
        let (_, doc) = try savePassport()
        let old = try await store.exportBackup(password: "correct horse").data
        try store.delete(doc)
        let empty = try await store.exportBackup(password: "correct horse")
        store.recordBackupSaved(empty)
        XCTAssertEqual(try store.documentsChanged(since: empty.snapshotAt), 0)

        _ = try await store.importBackup(old, password: "correct horse")
        XCTAssertEqual(try store.documentsChanged(since: empty.snapshotAt), 1, "the newer backup doesn't contain it")
        let full = try await store.exportBackup(password: "correct horse")
        store.recordBackupSaved(full)
        XCTAssertEqual(try store.documentsChanged(since: full.snapshotAt), 0)
    }

    /// The file picker can stay open for a while, and another window can change the wallet meanwhile.
    func testChangesMadeWhileABackupIsBeingSavedStayOutstanding() async throws {
        let (holder, _) = try savePassport()
        let other = try TestWallet()
        defer { other.cleanUp() }
        _ = try other.savePassportForBackup()
        let foreign = try await other.store.exportBackup(password: "correct horse").data

        let backup = try await store.exportBackup(password: "correct horse")
        // After the snapshot, before the user has saved the file: one edit and one restore.
        let draft = DocumentDraft(type: .bankCard, holderID: holder.id, defaultReminderDays: nil)
        try store.save(draft)
        _ = try await store.importBackup(foreign, password: "correct horse")
        store.recordBackupSaved(backup)

        let last = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: AppSettings.lastBackupKey))
        XCTAssertEqual(try store.documentsChanged(since: last), 2, "neither is in the saved file")
    }

    func testCombiningPeopleCountsTheirDocumentsAsChanged() throws {
        let (sam, _) = try savePassport()
        let target = try store.createHolder(name: "Alex Example")
        let backedUp = Date.now
        XCTAssertEqual(try store.documentsChanged(since: backedUp), 0)
        try store.mergeHolder(sam, into: target)
        XCTAssertEqual(try store.documentsChanged(since: backedUp), 1, "the backup still has the old owner")
    }

    func testCancelledRestoreAddsNothing() async throws {
        _ = try savePassport()
        let backup = try await store.exportBackup(password: "correct horse").data
        let other = try TestWallet()
        defer { other.cleanUp() }
        let restore = Task { try await other.store.importBackup(backup, password: "correct horse") }
        restore.cancel()
        do {
            _ = try await restore.value
            XCTFail("a cancelled restore must not complete")
        } catch {}
        XCTAssertTrue(try other.store.holders().isEmpty)
    }

    // MARK: Review round 1

    func testSavingAnEditHidesValuesRevealedBefore() async throws {
        let (_, doc) = try savePassport()
        let number = try XCTUnwrap(field(doc, "document_number"))
        store.privacy.reveal(try await store.revealValue(of: number), for: number.id)
        XCTAssertEqual(store.privacy.revealed[number.id], Fixture.passportNumber)

        let draft = try await store.editableDraft(for: doc)
        draft.set("document_number", "X1234567")
        try store.save(draft)
        XCTAssertNil(store.privacy.revealed[number.id], "the old number must not stay on screen after the edit")
    }

    func testRescanNeverMovesAnExistingDocumentAndCanRememberTheName() async throws {
        let (holder, doc) = try savePassport()
        let scan = suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01")

        let draft = try await store.editableDraft(for: doc)
        draft.applyScan(scan, holders: try store.holders())
        XCTAssertEqual(draft.holderID, holder.id, "\"Sam Sample\" doesn't match the scan, but the document stays theirs")
        XCTAssertNil(draft.newHolderName)
        XCTAssertEqual(draft.nameToRemember(for: holder), "Anna Maria Eriksson")
        try store.save(draft)
        XCTAssertEqual(holder.aliases, ["Anna Maria Eriksson"])
        XCTAssertEqual(try store.holders().count, 1)

        // The next scan of a new document now finds them, and there is nothing left to remember.
        let next = DocumentDraft(type: .passport, holderID: nil, defaultReminderDays: 30)
        next.applyScan(scan, holders: try store.holders())
        XCTAssertEqual(next.holderID, holder.id)
        XCTAssertNil(next.nameToRemember(for: holder))
    }

    func testScannedNameIsNotRememberedWhenDeclinedOrTyped() async throws {
        let (holder, doc) = try savePassport()
        let scan = suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01")
        let declined = try await store.editableDraft(for: doc)
        declined.applyScan(scan, holders: [holder])
        declined.remembersScannedName = false
        try store.save(declined)
        XCTAssertTrue(holder.aliases.isEmpty)

        // Names typed by hand say nothing about who the document belongs to.
        let typed = try await store.editableDraft(for: doc)
        typed.set("given_names", "ANNA")
        XCTAssertNil(typed.nameToRemember(for: holder))
    }

    func testReschedulingRemindersSkipsDocumentsAlreadyInTheirWindow() throws {
        let holder = try store.createHolder(name: "Sam Sample")
        func save(expiry: String, reminder: Int?) throws -> UUID {
            let draft = DocumentDraft(type: .passport, holderID: holder.id, defaultReminderDays: reminder)
            draft.reminderDays = reminder
            draft.set("expiry_date", expiry)
            return try store.save(draft).id
        }
        let now = try XCTUnwrap(ISODay.date(from: "2026-01-01")).addingTimeInterval(12 * 3600)
        let ahead = try save(expiry: "2026-06-01", reminder: 30)
        let inWindow = try save(expiry: "2026-01-20", reminder: 30)
        let dueToday = try save(expiry: "2026-01-31", reminder: 30)
        let off = try save(expiry: "2026-06-01", reminder: nil)
        let expired = try save(expiry: "2025-12-01", reminder: 30)
        wallet.reminders.updated = []
        wallet.reminders.cancelled = []

        try store.rescheduleReminders(now: now)
        XCTAssertEqual(wallet.reminders.updated.map(\.documentID), [ahead], "a fired reminder must not come back on every launch")
        XCTAssertEqual(Set(wallet.reminders.cancelled), [off, expired])
        XCTAssertFalse(wallet.reminders.cancelled.contains(inWindow))
        XCTAssertFalse(wallet.reminders.cancelled.contains(dueToday))
    }

    func testReschedulingKeepsWithinTheSystemLimit() throws {
        let holder = try store.createHolder(name: "Sam Sample")
        for i in 0..<(WalletStore.maxScheduledReminders + 5) {
            let draft = DocumentDraft(type: .passport, holderID: holder.id, defaultReminderDays: 30)
            draft.set("expiry_date", String(format: "2040-%02d-%02d", i / 28 + 1, i % 28 + 1))
            try store.save(draft)
        }
        wallet.reminders.updated = []
        try store.rescheduleReminders(now: try XCTUnwrap(ISODay.date(from: "2026-01-01")))
        XCTAssertEqual(wallet.reminders.updated.count, WalletStore.maxScheduledReminders)
        XCTAssertEqual(wallet.reminders.updated.first?.expiryDate, "2040-01-01", "the soonest expiry comes first")
    }

    func testEraseAlsoRemovesAttachmentFilesWithoutARecord() throws {
        _ = try savePassport()
        let orphan = wallet.location.attachments.appending(path: "\(UUID().uuidString).dwenc")
        try Data("left behind".utf8).write(to: orphan)
        try store.eraseEverything()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: wallet.location.attachments.path), [])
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
