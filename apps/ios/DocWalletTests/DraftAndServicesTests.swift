import DocWalletCore
import UserNotifications
import XCTest

@testable import DocWallet

final class DraftTests: XCTestCase {
    func testNewDraftUsesCoreTemplateDefaults() {
        let draft = DocumentDraft(type: .passport, holderID: UUID(), defaultReminderDays: 30)
        XCTAssertEqual(draft.fields.map(\.key), DocumentType.passport.template.fields.map(\.key))
        XCTAssertTrue(draft.fields.first { $0.key == "document_number" }!.isProtected)
        XCTAssertTrue(draft.fields.first { $0.key == "date_of_birth" }!.isProtected)
        XCTAssertFalse(draft.fields.first { $0.key == "issuing_country" }!.isProtected)
        XCTAssertEqual(draft.reminderDays, 30)
        XCTAssertTrue(draft.isDateIndexField(draft.fields.first { $0.key == "expiry_date" }!))
        XCTAssertNil(DocumentDraft(type: .birthCertificate, holderID: nil, defaultReminderDays: 30).reminderDays)
    }

    func testReminderDefaultsArePerType() {
        let defaults = UserDefaults.standard
        let key = AppSettings.reminderDaysKey(for: .passport)
        let saved = defaults.object(forKey: key)
        defer { defaults.set(saved, forKey: key) }

        defaults.removeObject(forKey: key)
        XCTAssertEqual(AppSettings.defaultReminderDays(for: .passport), 180)
        XCTAssertEqual(AppSettings.defaultReminderDays(for: .bankCard), AppSettings.suggestedReminderDays(for: .bankCard))
        XCTAssertNil(AppSettings.defaultReminderDays(for: .birthCertificate))
        defaults.set(60, forKey: key)
        XCTAssertEqual(AppSettings.defaultReminderDays(for: .passport), 60)
    }

    func testEveryTemplateHasPrimaryFields() {
        for type in DocumentType.all {
            XCTAssertFalse(type.template.fields.filter(\.primary).isEmpty, "\(type)")
        }
        XCTAssertFalse(DocumentType.passport.template.fields.first { $0.key == "mrz" }!.primary)
    }

    func testScannedNameSelectsMatchingHolder() {
        let anna = Holder(name: "Anna Maria Eriksson")
        let other = Holder(name: "Erik Eriksson")
        let scan = suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01")
        let draft = DocumentDraft(type: .passport, holderID: other.id, defaultReminderDays: 30)
        draft.applyScan(scan, holders: [other, anna])
        XCTAssertEqual(draft.holderID, anna.id)

        // Several matches keep the current holder.
        draft.holderID = other.id
        draft.matchHolder(in: [other, anna, Holder(name: "eriksson, ANNA MARIA")])
        XCTAssertEqual(draft.holderID, other.id)
        XCTAssertNil(draft.newHolderName)
        // Other names count too.
        let combined = Holder(name: "安娜")
        combined.aliases = ["Anna Maria Eriksson"]
        draft.matchHolder(in: [other, combined])
        XCTAssertEqual(draft.holderID, combined.id)
        // No match proposes a new person, created only on save.
        draft.matchHolder(in: [other, Holder(name: "Anna Eriksson")])
        XCTAssertNil(draft.holderID)
        XCTAssertEqual(draft.newHolderName, "Anna Maria Eriksson")
        XCTAssertTrue(draft.canSave)
        // Correcting a misread name renames the proposed person.
        draft.set("surname", "ERIKSEN")
        XCTAssertEqual(draft.newHolderName, "Anna Maria Eriksen")
        draft.set("surname", "ERIKSSON")
        // A later match drops the proposal.
        draft.matchHolder(in: [anna])
        XCTAssertEqual(draft.holderID, anna.id)
        XCTAssertNil(draft.newHolderName)

        // A later ambiguous match drops an earlier proposal, so nobody is added.
        draft.matchHolder(in: [])
        XCTAssertTrue(draft.proposesNewHolder)
        draft.matchHolder(in: [anna, Holder(name: "Eriksson Anna Maria")])
        XCTAssertNil(draft.newHolderName)
        XCTAssertFalse(draft.canSave, "the user picks the holder")
        // Repeated words count: "Ali Ali" doesn't match "Ali".
        let ali = DocumentDraft(type: .passport, holderID: nil, defaultReminderDays: 30)
        ali.set("given_names", "ALI")
        ali.set("surname", "ALI")
        ali.matchHolder(in: [Holder(name: "Ali")])
        XCTAssertEqual(ali.newHolderName, "Ali Ali")

        // Accepting only non-name suggestions leaves the holder alone, even with names already filled in.
        draft.holderID = other.id
        draft.applyScan(scan.filter { $0.key == "expiry_date" }, holders: [anna])
        XCTAssertEqual(draft.holderID, other.id)
        XCTAssertNil(draft.newHolderName)
    }

    func testAutofillNeverOverwritesWhatTheUserTyped() {
        let scan = suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01")
        let draft = DocumentDraft(type: .passport, holderID: nil, defaultReminderDays: 30)
        draft.set("surname", "TYPED")
        let result = draft.autofill(scan, holders: [])
        XCTAssertEqual(result.skipped, 1, "only the typed surname is skipped")
        XCTAssertEqual(result.filled, scan.count - 1)
        XCTAssertEqual(draft.fields.first { $0.key == "surname" }!.value, "TYPED")
        let number = draft.fields.first { $0.key == "document_number" }!
        XCTAssertEqual(number.value, Fixture.passportNumber)
        XCTAssertTrue(number.fromScan, "auto-filled values are flagged for checking")

        // A rescan may replace an earlier scan's untouched value, but not one the user corrected.
        draft.set("document_number", "CORRECTED")
        let again = draft.autofill(scan, holders: [])
        XCTAssertEqual(draft.fields.first { $0.key == "document_number" }!.value, "CORRECTED")
        XCTAssertEqual(again.skipped, 2)
    }

    func testAutofillLeavesAgreeingManualValuesManual() {
        let scan = suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01")
        let number = scan.first { $0.key == "document_number" }!.value
        let draft = DocumentDraft(type: .passport, holderID: nil, defaultReminderDays: 30)
        draft.set("document_number", number)
        let result = draft.autofill(scan, holders: [])
        XCTAssertEqual(result.skipped, 0, "agreeing is not a conflict")
        XCTAssertEqual(result.filled, scan.count - 1)
        XCTAssertFalse(draft.fields.first { $0.key == "document_number" }!.fromScan, "still the user's value")

        // So a later, different scan can't replace it.
        let misread = scan.map { s in
            s.key == "document_number" ? FieldSuggestion(key: s.key, value: "MISREAD1", verified: false) : s
        }
        XCTAssertEqual(draft.autofill(misread, holders: []).skipped, 1)
        XCTAssertEqual(draft.fields.first { $0.key == "document_number" }!.value, number)
    }

    func testScanSuggestionsStayFlaggedUntilEdited() {
        let draft = DocumentDraft(type: .passport, holderID: UUID(), defaultReminderDays: 30)
        draft.apply(suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01"))
        let i = draft.fields.firstIndex { $0.key == "document_number" }!
        XCTAssertEqual(draft.fields[i].value, Fixture.passportNumber)
        XCTAssertTrue(draft.fields[i].fromScan)
        draft.fields[i].value = "L898902C4"
        XCTAssertFalse(draft.fields[i].fromScan)
    }

    func testCanSaveRequiresHolderAndTitle() {
        let draft = DocumentDraft(type: .other, holderID: nil, defaultReminderDays: 30)
        XCTAssertFalse(draft.canSave)
        draft.holderID = UUID()
        XCTAssertTrue(draft.canSave)
        draft.title = "  "
        XCTAssertFalse(draft.canSave)
    }

    func testAttachmentLabels() {
        let draft = DocumentDraft(type: .nationalId, holderID: nil, defaultReminderDays: nil)
        XCTAssertEqual(draft.nextAttachmentLabel(for: .image), "Front")
        draft.attachments.append(DraftAttachment(kind: .image, label: "Front", pageCount: 1, newData: Data()))
        XCTAssertEqual(draft.nextAttachmentLabel(for: .image), "Back")
    }
}

final class ReminderTests: XCTestCase {
    func testReminderRequestUsesCoreDate() throws {
        let id = UUID()
        let request = try XCTUnwrap(NotificationReminderScheduler.request(
            for: ReminderInfo(documentID: id, title: "Passport", expiryDate: "2030-03-01", daysBefore: 30),
            today: "2026-01-01", now: .distantPast))
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(trigger.dateComponents.year, 2030)
        XCTAssertEqual(trigger.dateComponents.month, 1)
        XCTAssertEqual(trigger.dateComponents.day, 30)
        XCTAssertEqual(trigger.dateComponents.hour, 9)
        XCTAssertEqual(request.identifier, "expiry-\(id.uuidString)")
        XCTAssertFalse(request.content.body.contains("L898"), "no field values in notifications")
    }

    func testNoReminderWithoutExpiryOrWhenOff() {
        let id = UUID()
        XCTAssertNil(NotificationReminderScheduler.request(
            for: ReminderInfo(documentID: id, title: "x", expiryDate: nil, daysBefore: 30), today: "2026-01-01", now: .distantPast))
        XCTAssertNil(NotificationReminderScheduler.request(
            for: ReminderInfo(documentID: id, title: "x", expiryDate: "2030-01-01", daysBefore: nil), today: "2026-01-01", now: .distantPast))
        XCTAssertNil(NotificationReminderScheduler.request(
            for: ReminderInfo(documentID: id, title: "x", expiryDate: "2025-12-31", daysBefore: 30), today: "2026-01-01",
            now: .distantPast),
            "already expired")
    }

    /// A document added when its reminder day has already passed is still announced once, the next morning.
    func testDocumentAddedInsideItsReminderWindowStillGetsAReminder() throws {
        let request = try XCTUnwrap(NotificationReminderScheduler.request(
            for: ReminderInfo(documentID: UUID(), title: "Passport", expiryDate: "2026-01-10", daysBefore: 30),
            today: "2026-01-01", now: date("2026-01-01", hour: 15)))
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(trigger.dateComponents.month, 1)
        XCTAssertEqual(trigger.dateComponents.day, 2)
        XCTAssertEqual(trigger.dateComponents.hour, 9)
    }
}

extension ReminderTests {
    private func date(_ iso: String, hour: Int) -> Date {
        Calendar.current.date(byAdding: .hour, value: hour, to: ISODay.date(from: iso)!)!
    }

    func testReminderDueTodayAfterNineMovesToNextMorning() throws {
        let info = ReminderInfo(documentID: UUID(), title: "Passport", expiryDate: "2026-01-31", daysBefore: 30)
        let request = try XCTUnwrap(NotificationReminderScheduler.request(
            for: info, today: "2026-01-01", now: date("2026-01-01", hour: 15)))
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(trigger.dateComponents.day, 2)
        XCTAssertEqual(trigger.dateComponents.hour, 9)
        let before = try XCTUnwrap(NotificationReminderScheduler.request(
            for: info, today: "2026-01-01", now: date("2026-01-01", hour: 8)))
        XCTAssertEqual((before.trigger as? UNCalendarNotificationTrigger)?.dateComponents.day, 1)
    }

    func testReminderOnExpiryDayAfterNineFiresShortly() throws {
        let info = ReminderInfo(documentID: UUID(), title: "Passport", expiryDate: "2026-01-01", daysBefore: 0)
        let request = try XCTUnwrap(NotificationReminderScheduler.request(
            for: info, today: "2026-01-01", now: date("2026-01-01", hour: 15)))
        XCTAssertEqual((request.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval, 60)
    }
}

/// Notification center whose authorization suspends until the test releases it.
@MainActor
final class GatedCenter: NotificationCentering {
    var gate: CheckedContinuation<Void, Never>?
    var added: [String] = []

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        await withCheckedContinuation { gate = $0 }
        return true
    }
    func add(_ request: UNNotificationRequest) async throws { added.append(request.identifier) }
    nonisolated func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {}
}

@MainActor
final class ReminderSchedulerTests: XCTestCase {
    private func info(_ id: UUID) -> ReminderInfo {
        ReminderInfo(documentID: id, title: "Passport", expiryDate: ISODay.string(from: .now.addingTimeInterval(400 * 86_400)), daysBefore: 30)
    }

    private func waitForGate(_ center: GatedCenter) async {
        while center.gate == nil { await Task.yield() }
    }

    func testCancelWhileAuthorizationPendingDoesNotResurrectReminder() async {
        let center = GatedCenter()
        let scheduler = NotificationReminderScheduler(center: center)
        let id = UUID()
        scheduler.update(info(id))
        let task = scheduler.pending[id]
        await waitForGate(center)
        scheduler.cancel(documentID: id)
        center.gate?.resume()
        await task?.value
        XCTAssertTrue(center.added.isEmpty)
    }

    func testOnlyTheNewestUpdateIsScheduled() async {
        let center = GatedCenter()
        let scheduler = NotificationReminderScheduler(center: center)
        let id = UUID()
        scheduler.update(info(id))
        let stale = scheduler.pending[id]
        await waitForGate(center)
        let staleGate = center.gate
        center.gate = nil
        scheduler.update(info(id))
        let fresh = scheduler.pending[id]
        await waitForGate(center)
        staleGate?.resume()
        center.gate?.resume()
        await stale?.value
        await fresh?.value
        XCTAssertEqual(center.added, [NotificationReminderScheduler.identifier(id)])
    }
}

final class BackupFileTests: XCTestCase {
    func testRoundTripAndTamperDetection() throws {
        let id = UUID()
        let file = try BackupFile.seal(walletJSON: "{}", attachments: [id: Data([1, 2, 3])], password: "password1", iterations: 1_000)
        let opened = try BackupFile.open(file, password: "password1")
        XCTAssertEqual(opened.walletJSON, "{}")
        XCTAssertEqual(opened.attachments[id], Data([1, 2, 3]))

        var tampered = file
        tampered[6] ^= 0x01  // iteration count in the authenticated header
        XCTAssertThrowsError(try BackupFile.open(tampered, password: "password1"))
        XCTAssertThrowsError(try BackupFile.open(Data("nope".utf8), password: "password1")) {
            XCTAssertEqual($0 as? BackupError, .notABackup)
        }
        XCTAssertThrowsError(try BackupFile.seal(walletJSON: "{}", attachments: [:], password: "short")) {
            XCTAssertEqual($0 as? BackupError, .weakPassword)
        }
    }

    func testPBKDF2KnownAnswer() {
        // RFC 7914 §11 PBKDF2-HMAC-SHA256 test vector ("passwd", "salt", c=1), first 32 bytes.
        let key = try! BackupFile.deriveKey(password: "passwd", salt: Data("salt".utf8), iterations: 1)
        let hex = key.withUnsafeBytes { $0.map { String(format: "%02x", $0) }.joined() }
        XCTAssertEqual(hex, "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc")
    }
}
