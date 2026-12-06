import DocWalletCore
import XCTest

@testable import DocWallet

/// Type detection through the bindings, and changing a new draft's type.
final class AddFlowTests: XCTestCase {
    func testTypeDetectionComesFromRust() {
        let passport = detectDocumentType(ocrText: "noise\n" + Fixture.mrz, today: "2026-01-01")
        XCTAssertEqual(passport?.documentType, .passport)
        XCTAssertEqual(passport?.confident, true)
        XCTAssertEqual(detectDocumentType(ocrText: "DRIVING LICENCE", today: "2026-01-01")?.documentType, .drivingLicence)
        XCTAssertNil(detectDocumentType(ocrText: "", today: "2026-01-01"))
        XCTAssertEqual(commonDocumentTypes().first, .passport)
    }

    func testRetypeKeepsTypedValuesAndDropsScannedOnes() {
        let draft = DocumentDraft(type: .passport, holderID: UUID(), defaultReminderDays: 180)
        draft.apply(suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01"))
        let i = draft.fields.firstIndex { $0.key == "issuing_authority" }!
        draft.fields[i].value = "Utopia Office"
        draft.fields.append(
            DraftField(key: "custom", label: "Notes", kind: .text, sensitivity: .sensitive, isProtected: true, isCustom: true, value: "x"))

        draft.retype(to: .nationalId, defaultReminderDays: 90)

        XCTAssertEqual(draft.type, .nationalId)
        XCTAssertEqual(draft.title, DocumentType.nationalId.localizedName, "a title naming the old type follows")
        XCTAssertEqual(draft.reminderDays, 90)
        XCTAssertEqual(draft.fields.first { $0.key == "issuing_authority" }?.value, "Utopia Office", "typed by the user")
        XCTAssertEqual(draft.fields.first { $0.key == "surname" }?.value, "", "scanned values are read again")
        XCTAssertTrue(draft.fields.contains { $0.isCustom && $0.value == "x" })
        XCTAssertEqual(
            draft.fields.filter { !$0.isCustom }.map(\.key), DocumentType.nationalId.template.fields.map(\.key))
    }

    func testRetypeKeepsACustomTitleAndNeverTouchesSavedDocuments() {
        let draft = DocumentDraft(type: .bankCard, holderID: UUID(), defaultReminderDays: 30)
        draft.title = "Travel card"
        draft.retype(to: .insuranceCard, defaultReminderDays: 30)
        XCTAssertEqual(draft.title, "Travel card")

        let saved = DocumentDraft(
            existingID: UUID(), type: .passport, holderID: nil, title: "P", fields: [], attachments: [], reminderDays: nil)
        saved.retype(to: .visa, defaultReminderDays: nil)
        XCTAssertEqual(saved.type, .passport)
    }

    func testValuesLostCountsOnlyTypedValuesWithoutAField() {
        let draft = DocumentDraft(type: .passport, holderID: UUID(), defaultReminderDays: 180)
        draft.apply(suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01"))
        XCTAssertEqual(draft.valuesLost(byRetypingTo: .bankCard), [], "scanned values are read again, not lost")
        let i = draft.fields.firstIndex { $0.key == "place_of_birth" }!
        draft.fields[i].value = "Utopia City"
        XCTAssertEqual(draft.valuesLost(byRetypingTo: .nationalId).count, 1, "national IDs have no place of birth")
        XCTAssertEqual(draft.valuesLost(byRetypingTo: .passport), [])
    }

    func testRetypeDroppingTheScannedNameRestoresTheHolder() {
        let holder = UUID()
        let draft = DocumentDraft(type: .passport, holderID: holder, defaultReminderDays: 180)
        draft.applyScan(suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01"), holders: [])
        XCTAssertNil(draft.holderID)
        XCTAssertNotNil(draft.newHolderName, "the scanned name proposes a new person")

        draft.retype(to: .bankCard, defaultReminderDays: nil)

        XCTAssertEqual(draft.holderID, holder)
        XCTAssertFalse(draft.proposesNewHolder)
        XCTAssertTrue(draft.canSave)
    }

    func testRescanAfterChoosingTheProposedPersonAgainKeepsTheHolderBeforeTheScan() {
        let chosen = Holder(name: "Erik Eriksson")
        let scan = suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01")
        let draft = DocumentDraft(type: .passport, holderID: chosen.id, defaultReminderDays: 180)
        draft.applyScan(scan, holders: [chosen])
        XCTAssertNotNil(draft.newHolderName, "the scanned name proposes a new person")
        draft.chooseHolder(chosen.id)
        draft.chooseHolder(nil)  // back to the proposed person
        draft.applyScan(scan, holders: [chosen])

        draft.retype(to: .bankCard, defaultReminderDays: nil)

        XCTAssertEqual(draft.holderID, chosen.id)
        XCTAssertTrue(draft.canSave)
    }

    func testRetypeDroppingTheScannedNameRestoresTheHolderBeforeAMatch() {
        let chosen = Holder(name: "Erik Eriksson")
        let anna = Holder(name: "Anna Maria Eriksson")
        let draft = DocumentDraft(type: .passport, holderID: chosen.id, defaultReminderDays: 180)
        draft.applyScan(
            suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01"), holders: [chosen, anna])
        XCTAssertEqual(draft.holderID, anna.id, "the scanned name matches an existing person")

        draft.retype(to: .bankCard, defaultReminderDays: nil)

        XCTAssertEqual(draft.holderID, chosen.id, "no name is left to match on: back to the person chosen first")
        XCTAssertFalse(draft.proposesNewHolder)
    }

    func testRetypeKeepsAHolderTheUserChoseAfterTheScan() {
        let chosen = Holder(name: "Erik Eriksson")
        let anna = Holder(name: "Anna Maria Eriksson")
        let later = UUID()
        let draft = DocumentDraft(type: .passport, holderID: chosen.id, defaultReminderDays: 180)
        draft.applyScan(
            suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01"), holders: [chosen, anna])
        draft.chooseHolder(later)
        draft.retype(to: .bankCard, defaultReminderDays: nil)
        XCTAssertEqual(draft.holderID, later)

        // Choosing the scan's pick explicitly (after another person) also stands.
        let again = DocumentDraft(type: .passport, holderID: chosen.id, defaultReminderDays: 180)
        again.applyScan(
            suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01"), holders: [chosen, anna])
        again.chooseHolder(chosen.id)
        again.chooseHolder(anna.id)
        again.retype(to: .bankCard, defaultReminderDays: nil)
        XCTAssertEqual(again.holderID, anna.id)
    }

    func testRetypeKeepsAReminderTheUserChanged() {
        let draft = DocumentDraft(type: .passport, holderID: UUID(), defaultReminderDays: 180)
        draft.retype(to: .nationalId, defaultReminderDays: 90)
        XCTAssertEqual(draft.reminderDays, 90, "an untouched reminder follows the new type's default")
        draft.reminderDays = nil
        draft.retype(to: .drivingLicence, defaultReminderDays: 60)
        XCTAssertNil(draft.reminderDays, "a reminder turned off stays off")
        draft.retype(to: .birthCertificate, defaultReminderDays: nil)
        XCTAssertNil(draft.reminderDays, "birth certificates don't expire")
        draft.retype(to: .visa, defaultReminderDays: 14)
        XCTAssertEqual(draft.reminderDays, 14, "from a type without expiry, the new default")
    }

    func testDatePickerKeepsAnOutOfRangeValueButRefusesAnother() {
        let hint = dateFieldHint(documentType: .passport, key: "date_of_birth", today: "2026-06-01")
        XCTAssertNil(hint.outOfRange("1990-01-01", keeping: ""))
        XCTAssertEqual(hint.outOfRange("2027-01-01", keeping: ""), .after("2026-06-01"))
        XCTAssertEqual(hint.outOfRange("1899-12-31", keeping: ""), .before("1900-01-01"))
        // A scanned future birth date can stay as it is, but not become another future date.
        XCTAssertNil(hint.outOfRange("2030-05-05", keeping: "2030-05-05"))
        XCTAssertEqual(hint.outOfRange("2030-05-06", keeping: "2030-05-05"), .after("2026-06-01"))
        XCTAssertNil(hint.outOfRange("1990-01-01", keeping: "2030-05-05"))
        // Expiry dates have no bounds.
        let expiry = dateFieldHint(documentType: .passport, key: "expiry_date", today: "2026-06-01")
        XCTAssertNil(expiry.outOfRange("1990-01-01", keeping: ""))
    }

    func testContentSignatureNoticesEdits() {
        let draft = DocumentDraft(type: .passport, holderID: UUID(), defaultReminderDays: 180)
        let start = draft.contentSignature
        XCTAssertEqual(draft.contentSignature, start)
        draft.fields[0].value = "A"
        XCTAssertNotEqual(draft.contentSignature, start)
        draft.fields[0].value = ""
        XCTAssertEqual(draft.contentSignature, start, "undoing an edit is no change")
        draft.reminderDays = 7
        XCTAssertNotEqual(draft.contentSignature, start)
    }

    func testRecognisedPagesAreReleased() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let page = try XCTUnwrap(context.makeImage())
        let draft = DocumentDraft(type: .passport, holderID: UUID(), defaultReminderDays: 180)
        let read = DraftAttachment(kind: .pdf, label: "", pageCount: 2, newData: Data([1]), ocrImages: [page, page])
        let unread = DraftAttachment(kind: .image, label: "", pageCount: 1, newData: Data([2]), ocrImages: [page])
        draft.attachments = [read, unread]

        draft.remember([read.id: "text"])

        XCTAssertEqual(draft.recognizedTexts, [read.id: "text"])
        XCTAssertEqual(draft.attachments[0].ocrImages?.count, 0, "read once, its pages are dropped")
        XCTAssertEqual(draft.attachments[1].ocrImages?.count, 1, "not read yet")
    }

    func testCachedTextsAreReusedAndOnlyForTheGivenAttachments() async {
        let kept = DraftAttachment(kind: .image, label: "", pageCount: 1, newData: nil)
        let gone = UUID()
        let texts = await OCRService.texts(for: [kept], cached: [kept.id: "cached", gone: "old"], today: "2026-01-01")
        XCTAssertEqual(texts, [kept.id: "cached"])
    }
}
