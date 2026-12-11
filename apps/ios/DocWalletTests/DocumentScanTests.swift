import DocWalletCore
import PDFKit
import UIKit
import XCTest

@testable import DocWallet

/// A synthetic document page: rows of text drawn the way a card or certificate prints them. Every value is
/// made up (ICAO 9303 "Utopia" specimens, test card numbers, a computed resident ID number).
struct SyntheticPage {
    /// One printed row: pieces left to right, bottom-aligned, each with its own size (small label, large value).
    struct Row {
        var pieces: [(text: String, size: CGFloat)]
        var monospaced = false

        static func text(_ text: String, size: CGFloat = 34) -> Row { Row(pieces: [(text, size)]) }
        /// Machine-readable zone line: fixed pitch, like OCR-B.
        static func mrz(_ text: String) -> Row { Row(pieces: [(text, 34)], monospaced: true) }
        static func labelled(_ label: String, _ value: String) -> Row { Row(pieces: [(label, 22), (value, 40)]) }
    }

    var rows: [Row]
    var width: CGFloat = 1300
    /// Degrees; a photographed card is never perfectly straight.
    var rotation: CGFloat = 0
    var paper = UIColor.white
    var ink = UIColor.black

    private var size: CGSize { CGSize(width: width, height: CGFloat(rows.count) * 80 + 120) }

    private func draw(in bounds: CGRect) {
        paper.setFill()
        UIRectFill(bounds)
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.translateBy(x: bounds.midX, y: bounds.midY)
        context.rotate(by: rotation * .pi / 180)
        context.translateBy(x: -bounds.midX, y: -bounds.midY)
        for (i, row) in rows.enumerated() {
            var x: CGFloat = 50
            let baseline = 110 + CGFloat(i) * 80
            for piece in row.pieces {
                let font = row.monospaced
                    ? UIFont.monospacedSystemFont(ofSize: piece.size, weight: .regular)
                    : UIFont.systemFont(ofSize: piece.size, weight: .regular)
                let text = NSAttributedString(string: piece.text, attributes: [.font: font, .foregroundColor: ink])
                text.draw(at: CGPoint(x: x, y: baseline - font.ascender))
                x += text.size().width + 24
            }
        }
    }

    var jpeg: Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bounds = CGRect(origin: .zero, size: size)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in draw(in: bounds) }.jpegData(compressionQuality: 0.9)!
    }

    var pdf: Data {
        let bounds = CGRect(origin: .zero, size: size)
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            draw(in: bounds)
        }
    }

    var imageAttachment: DraftAttachment { DraftAttachment(kind: .image, label: "Scan", pageCount: 1, newData: jpeg) }
    var pdfAttachment: DraftAttachment { DraftAttachment(kind: .pdf, label: "PDF", pageCount: 1, newData: pdf) }
}

/// End to end for every kind of document: a rendered page goes through real Vision text recognition and the
/// Rust suggestion rules, exactly as "Suggest Details from Scan" does in the editor.
///
/// The assertions lean on what the app promises: a value marked verified is right, and nothing is suggested
/// that isn't on the page. Unverified values are checked too, since these pages are clean renderings.
final class DocumentScanTests: XCTestCase {
    private let today: IsoDate = "2026-01-01"

    private static let td3 = Fixture.mrz.components(separatedBy: "\n")
    private static let td1 = ["I<UTOD231458907<<<<<<<<<<<<<<<", "7408122F1204159UTO<<<<<<<<<<<6", "ERIKSSON<<ANNA<MARIA<<<<<<<<<<"]
    private static let td2 = ["I<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<", "D231458907UTO7408122F1204159<<<<<<<6"]
    /// Synthetic resident ID: region 110101, born 1990-03-07, sequence 123, with its MOD 11-2 check digit.
    private static let residentID = "110101199003071233"

    private struct Scan {
        let result: SuggestionResult
        func value(_ key: String) -> String? { result.suggestions.first { $0.key == key }?.value }
        func verified(_ key: String) -> Bool? { result.suggestions.first { $0.key == key }?.verified }
        var keys: Set<String> { Set(result.suggestions.map(\.key)) }
        var summary: String { result.suggestions.map { "\($0.key)=\($0.value)\($0.verified ? " ✓" : "")" }.joined(separator: ", ") }
    }

    private func scan(_ attachments: [DraftAttachment], as type: DocumentType) async -> Scan {
        let texts = await OCRService.recognizeText(in: attachments, today: today)
        return Scan(result: OCRService.suggestions(texts: texts, for: type, today: today))
    }

    private func scan(_ rows: [SyntheticPage.Row], as type: DocumentType) async -> Scan {
        await scan([SyntheticPage(rows: rows).imageAttachment], as: type)
    }

    /// ICAO 9303 check digit (weights 7, 3, 1), to build specimen lines the standard has no example for.
    private static func checkDigit(_ field: String) -> String {
        let weights = [7, 3, 1]
        let sum = field.unicodeScalars.enumerated().reduce(0) { sum, item in
            let c = item.element
            let value = c == "<" ? 0 : c.properties.numericType != nil ? Int(c.value) - 48 : Int(c.value) - 55
            return sum + value * weights[item.offset % 3]
        }
        return String(sum % 10)
    }

    // MARK: Identity

    func testPassport() async {
        let scan = await scan(
            [.text("PASSPORT   PASSEPORT   UTOPIA"), .labelled("Surname", "ERIKSSON"), .labelled("Given names", "ANNA MARIA"),
             .labelled("Date of issue", "16 04 2002"), .text("")] + Self.td3.map(SyntheticPage.Row.mrz),
            as: .passport)
        XCTAssertEqual(scan.value("document_number"), Fixture.passportNumber, scan.summary)
        XCTAssertEqual(scan.verified("document_number"), true)
        XCTAssertEqual(scan.value("surname"), "ERIKSSON")
        XCTAssertEqual(scan.value("given_names"), "ANNA MARIA")
        XCTAssertEqual(scan.value("nationality"), "UTO")
        XCTAssertEqual(scan.value("issuing_country"), "UTO")
        XCTAssertEqual(scan.value("date_of_birth"), "1974-08-12")
        XCTAssertEqual(scan.verified("date_of_birth"), true)
        XCTAssertEqual(scan.value("sex"), "F")
        XCTAssertEqual(scan.value("expiry_date"), "2012-04-15")
        XCTAssertEqual(scan.verified("expiry_date"), true)
        XCTAssertEqual(scan.value("personal_number"), "ZE184226B")
        XCTAssertEqual(scan.verified("mrz"), true, "every check digit matched")
        XCTAssertEqual(scan.value("issue_date"), "2002-04-16", "the MRZ has no issue date; it comes from the label")
        XCTAssertEqual(scan.verified("issue_date"), false)
    }

    func testNationalIDCardWithThreeLineMRZ() async {
        let scan = await scan(
            [.text("If found, please return to the issuing authority"), .text("")] + Self.td1.map(SyntheticPage.Row.mrz),
            as: .nationalId)
        XCTAssertEqual(scan.value("document_number"), "D23145890", scan.summary)
        XCTAssertEqual(scan.verified("document_number"), true)
        XCTAssertEqual(scan.value("surname"), "ERIKSSON")
        XCTAssertEqual(scan.value("given_names"), "ANNA MARIA")
        XCTAssertEqual(scan.value("date_of_birth"), "1974-08-12")
        XCTAssertEqual(scan.value("expiry_date"), "2012-04-15")
        XCTAssertEqual(scan.verified("mrz"), true)
    }

    func testNationalIDCardWithTwoLineMRZ() async {
        let scan = await scan([.text("IDENTITY CARD"), .text("")] + Self.td2.map(SyntheticPage.Row.mrz), as: .nationalId)
        XCTAssertEqual(scan.value("document_number"), "D23145890", scan.summary)
        XCTAssertEqual(scan.verified("document_number"), true)
        XCTAssertEqual(scan.value("nationality"), "UTO")
        XCTAssertEqual(scan.verified("mrz"), true)
    }

    /// No MRZ and no Latin labels: the number's own check digit verifies it, and it carries birth date and sex.
    func testChineseResidentIDFrontAndBack() async {
        let front = SyntheticPage(rows: [.text("SAMPLE"), .text("1990  3  7"), .text(""), .text(Self.residentID, size: 44)])
        let back = SyntheticPage(rows: [.text("SAMPLE AUTHORITY"), .text(""), .text("2016.03.07-2036.03.07", size: 40)])
        let scan = await scan([front.imageAttachment, back.imageAttachment], as: .nationalId)
        XCTAssertEqual(scan.value("document_number"), Self.residentID, scan.summary)
        XCTAssertEqual(scan.verified("document_number"), true)
        XCTAssertEqual(scan.value("date_of_birth"), "1990-03-07")
        XCTAssertEqual(scan.verified("date_of_birth"), true)
        XCTAssertEqual(scan.value("sex"), "M")
        XCTAssertEqual(scan.value("issue_date"), "2016-03-07")
        XCTAssertEqual(scan.value("expiry_date"), "2036-03-07")
        XCTAssertEqual(scan.verified("expiry_date"), false, "a printed period has no check digit")
        XCTAssertFalse(scan.result.differentCards)
    }

    // MARK: Travel and residence

    /// Front of a permit with bilingual labels in one row and the values in the row below.
    func testResidencePermitWithLabelsAboveValues() async {
        let scan = await scan(
            [.text("VERBLIJFSDOCUMENT   RESIDENCE PERMIT"), .text("GEBOORTEDATUM/DATE OF BIRTH", size: 22), .text("27 05 1993", size: 40),
             .text("VERV. VOOR/CARD EXPIRY", size: 22), .text("23 11 2028", size: 40)],
            as: .residencePermit)
        XCTAssertEqual(scan.value("date_of_birth"), "1993-05-27", scan.summary)
        XCTAssertEqual(scan.value("expiry_date"), "2028-11-23")
        XCTAssertEqual(scan.verified("expiry_date"), false)
        XCTAssertNil(scan.value("document_number"), "nothing on this side is a document number")
    }

    func testResidencePermitBackWithMRZ() async {
        let scan = await scan(Self.td1.map(SyntheticPage.Row.mrz), as: .residencePermit)
        XCTAssertEqual(scan.value("document_number"), "D23145890", scan.summary)
        XCTAssertEqual(scan.verified("document_number"), true)
        XCTAssertEqual(scan.value("expiry_date"), "2012-04-15")
    }

    /// A visa's zone (ICAO 9303 part 7) has per-field check digits but no overall one.
    func testVisa() async {
        let number = "V12345678", birth = "740812", expiry = "270415"
        let line2 = number + Self.checkDigit(number) + "UTO" + birth + Self.checkDigit(birth) + "F" + expiry + Self.checkDigit(expiry)
        let lines = ["V<UTOERIKSSON<<ANNA<MARIA", line2].map { $0.padding(toLength: 44, withPad: "<", startingAt: 0) }
        let scan = await scan([.text("VISA   UTOPIA"), .text("")] + lines.map(SyntheticPage.Row.mrz), as: .visa)
        XCTAssertEqual(scan.value("document_number"), number, scan.summary)
        XCTAssertEqual(scan.verified("document_number"), true)
        XCTAssertEqual(scan.value("surname"), "ERIKSSON")
        XCTAssertEqual(scan.value("expiry_date"), "2027-04-15")
        XCTAssertEqual(scan.verified("expiry_date"), true)
        XCTAssertEqual(scan.verified("mrz"), false, "without an overall check digit the zone as a whole stays unconfirmed")
    }

    // MARK: Driving

    func testDrivingLicenceWithSmallLabelsBesideLargeValues() async {
        let scan = await scan(
            [.text("DRIVING LICENSE"), .labelled("License No.", "1234567"), .labelled("Name", "SAM SAMPLE"),
             .labelled("Date of Birth", "01-02-1990"), .labelled("Issue Date", "16-10-2025"), .labelled("Expiry Date", "15-10-2027"),
             .labelled("Place of Issue", "Utopia City")],
            as: .drivingLicence)
        XCTAssertEqual(scan.value("document_number"), "1234567", scan.summary)
        XCTAssertEqual(scan.value("date_of_birth"), "1990-02-01")
        XCTAssertEqual(scan.value("issue_date"), "2025-10-16")
        XCTAssertEqual(scan.value("expiry_date"), "2027-10-15")
        XCTAssertTrue(scan.result.suggestions.allSatisfy { !$0.verified }, "a licence has no check digits: \(scan.summary)")
    }

    // MARK: Finance and insurance

    func testBankCard() async {
        let scan = await scan(
            [.text("SYNTHETIC BANK"), .text(""), .text("4111 1111 1111 1111", size: 48), .labelled("VALID THRU", "07/31"),
             .text("SAM SAMPLE"), .text("IBAN DE89 3704 0044 0532 0130 00", size: 28)],
            as: .bankCard)
        XCTAssertEqual(scan.value("card_number"), Fixture.cardNumber, scan.summary)
        XCTAssertEqual(scan.verified("card_number"), true)
        XCTAssertEqual(scan.value("iban"), Fixture.iban)
        XCTAssertEqual(scan.verified("iban"), true)
        XCTAssertEqual(scan.value("card_expiry"), "07/31")
        XCTAssertEqual(scan.verified("card_expiry"), false)
    }

    /// One wrong digit: the number fails its check and is left out rather than suggested as it was read.
    func testBankCardNumberFailingItsCheckIsNotSuggested() async {
        let scan = await scan([.text("SYNTHETIC BANK"), .text("4111 1111 1111 1112", size: 48), .labelled("VALID THRU", "07/31")], as: .bankCard)
        XCTAssertNil(scan.value("card_number"), scan.summary)
        XCTAssertEqual(scan.value("card_expiry"), "07/31")
    }

    func testInsuranceCard() async {
        let scan = await scan(
            [.text("EXAMPLE HEALTH INSURANCE"), .labelled("Member", "SAM SAMPLE"), .labelled("Date of birth", "01.02.1990"),
             .labelled("Valid until", "31.12.2027")],
            as: .insuranceCard)
        XCTAssertEqual(scan.value("date_of_birth"), "1990-02-01", scan.summary)
        XCTAssertEqual(scan.value("expiry_date"), "2027-12-31")
    }

    // MARK: Certificates and everything else

    func testBirthCertificateAsPDF() async {
        let page = SyntheticPage(rows: [
            .text("CERTIFICATE OF BIRTH", size: 44), .labelled("Name", "SAM SAMPLE"), .labelled("Date of birth", "01 02 1990"),
            .labelled("Place of birth", "Utopia City"), .labelled("Date of issue", "20 02 1990"),
        ])
        let scan = await scan([page.pdfAttachment], as: .birthCertificate)
        XCTAssertEqual(scan.value("date_of_birth"), "1990-02-01", scan.summary)
        XCTAssertEqual(scan.value("issue_date"), "1990-02-20")
    }

    func testMarriageCertificate() async {
        let scan = await scan(
            [.text("CERTIFICATE OF MARRIAGE", size: 44), .labelled("Registration office", "Utopia City"),
             .labelled("Date of issue", "05/06/2021")],
            as: .marriageCertificate)
        XCTAssertEqual(scan.value("issue_date"), "2021-06-05", scan.summary)
        XCTAssertNil(scan.value("date_of_birth"), "the template has no such field, so nothing is suggested for it")
    }

    func testOtherDocument() async {
        let scan = await scan(
            [.text("MEMBERSHIP CARD"), .labelled("Licence number", "AB123456"), .labelled("Issue date", "01-03-2024"),
             .labelled("Expiry date", "28-02-2029")],
            as: .other)
        XCTAssertEqual(scan.value("document_number"), "AB123456", scan.summary)
        XCTAssertEqual(scan.value("issue_date"), "2024-03-01")
        XCTAssertEqual(scan.value("expiry_date"), "2029-02-28")
    }

    // MARK: What must not be suggested

    func testPageWithoutDetailsSuggestsNothing() async {
        let scan = await scan([.text("Thank you for your visit"), .text("Opening hours 9 to 5")], as: .passport)
        XCTAssertTrue(scan.result.foundText)
        XCTAssertTrue(scan.result.suggestions.isEmpty, scan.summary)
    }

    func testBlankPageFindsNoText() async {
        let scan = await scan([SyntheticPage.Row](), as: .passport)
        XCTAssertFalse(scan.result.foundText)
        XCTAssertTrue(scan.result.suggestions.isEmpty)
    }

    /// The kind of document decides what a page can fill in: a passport page offers a bank card nothing.
    func testSuggestionsStayWithinTheDocumentType() async {
        let rows = [SyntheticPage.Row.text("PASSPORT"), .text("")] + Self.td3.map(SyntheticPage.Row.mrz)
        let scan = await scan(rows, as: .bankCard)
        XCTAssertTrue(scan.result.suggestions.isEmpty, scan.summary)
        for type in DocumentType.all {
            let keys = Set(type.template.fields.map(\.key))
            let scan = await self.scan(rows, as: type)
            XCTAssertTrue(scan.keys.isSubset(of: keys), "\(type.rawValue): \(scan.summary)")
        }
    }

    func testTwoDifferentCardsAreRefused() async {
        let passport = SyntheticPage(rows: Self.td3.map(SyntheticPage.Row.mrz))
        let idCard = SyntheticPage(rows: Self.td1.map(SyntheticPage.Row.mrz))
        let scan = await scan([passport.imageAttachment, idCard.imageAttachment], as: .passport)
        XCTAssertTrue(scan.result.differentCards)
        XCTAssertTrue(scan.result.suggestions.isEmpty, "values of two cards must never be mixed: \(scan.summary)")
    }

    // MARK: Imperfect scans

    /// Tilted, on grey paper, in faded ink: whatever is still marked verified must be exactly right.
    func testTiltedLowContrastPassportPhoto() async {
        let page = SyntheticPage(
            rows: [.text("PASSPORT   UTOPIA"), .text("")] + Self.td3.map(SyntheticPage.Row.mrz), rotation: 1.5,
            paper: UIColor(white: 0.82, alpha: 1), ink: UIColor(white: 0.25, alpha: 1))
        let scan = await scan([page.imageAttachment], as: .passport)
        XCTAssertEqual(scan.value("document_number"), Fixture.passportNumber, scan.summary)
        XCTAssertEqual(scan.verified("document_number"), true)
        XCTAssertEqual(scan.value("expiry_date"), "2012-04-15")
    }

    func testVerifiedValuesAreNeverWrongAtAnyTilt() async {
        for rotation in [-4.0, -2.0, 2.0, 4.0] {
            let page = SyntheticPage(rows: [.text("ID CARD"), .text("")] + Self.td1.map(SyntheticPage.Row.mrz), rotation: rotation)
            let scan = await scan([page.imageAttachment], as: .nationalId)
            if scan.verified("document_number") == true {
                XCTAssertEqual(scan.value("document_number"), "D23145890", "tilt \(rotation): \(scan.summary)")
            }
            if scan.verified("date_of_birth") == true {
                XCTAssertEqual(scan.value("date_of_birth"), "1974-08-12", "tilt \(rotation): \(scan.summary)")
            }
        }
    }
}
