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

    func testCachedTextsAreReusedAndOnlyForTheGivenAttachments() async {
        let kept = DraftAttachment(kind: .image, label: "", pageCount: 1, newData: nil)
        let gone = UUID()
        let texts = await OCRService.texts(for: [kept], cached: [kept.id: "cached", gone: "old"], today: "2026-01-01")
        XCTAssertEqual(texts, [kept.id: "cached"])
    }
}
