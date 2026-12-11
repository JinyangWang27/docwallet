import DocWalletCore
import UIKit
import XCTest

@testable import DocWallet

/// Runs real Vision OCR on a rendered synthetic passport page, then the Rust MRZ parser.
final class OCRTests: XCTestCase {
    private func renderPassportPage() -> Data {
        let lines = ["PASSPORT  UTOPIA", "Surname ERIKSSON", ""] + Fixture.mrz.components(separatedBy: "\n")
        let font = UIFont.monospacedSystemFont(ofSize: 34, weight: .regular)
        let size = CGSize(width: 1100, height: 520)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            for (i, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 40, y: 60 + CGFloat(i) * 80), withAttributes: [.font: font, .foregroundColor: UIColor.black])
            }
        }
        return image.jpegData(compressionQuality: 0.95)!
    }

    func testScanToVerifiedPassportSuggestions() async throws {
        let attachment = DraftAttachment(kind: .image, label: "Front", pageCount: 1, newData: renderPassportPage())
        let text = await OCRService.recognizeText(in: [attachment], today: "2026-01-01").joined(separator: "\n")
        XCTAssertFalse(text.isEmpty)
        let suggestions = suggestFields(documentType: .passport, ocrText: text, today: "2026-01-01")
        let number = try XCTUnwrap(suggestions.first { $0.key == "document_number" }, "OCR text:\n\(text)")
        XCTAssertEqual(number.value, Fixture.passportNumber)
        XCTAssertTrue(number.verified)
        XCTAssertEqual(suggestions.first { $0.key == "date_of_birth" }?.value, "1974-08-12")
    }

    /// A synthetic Chinese resident ID front (fake name, synthetic number): the name needs the Chinese pass.
    func testChineseIDCardNameNumberAndBirthDate() async throws {
        let lines = ["姓名  王小明", "性别  男    民族  汉", "出生  1990 年 3 月 7 日", "公民身份号码  110101199003071233"]
        let font = UIFont.systemFont(ofSize: 40)
        let size = CGSize(width: 1100, height: 420)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            for (i, line) in lines.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 40, y: 50 + CGFloat(i) * 90), withAttributes: [.font: font, .foregroundColor: UIColor.black])
            }
        }
        let attachment = DraftAttachment(kind: .image, label: "Front", pageCount: 1, newData: image.jpegData(compressionQuality: 0.95)!)
        let texts = await OCRService.recognizeText(in: [attachment], today: "2026-01-01")
        let result = OCRService.suggestions(texts: texts, for: .nationalId, today: "2026-01-01")
        let value = { (key: String) in result.suggestions.first { $0.key == key }?.value }
        XCTAssertEqual(value("surname"), "王", "\(result.suggestions)")
        XCTAssertEqual(value("given_names"), "小明")
        XCTAssertEqual(value("document_number"), "110101199003071233")
        XCTAssertEqual(value("date_of_birth"), "1990-03-07")
    }

    func testSplitMRZPiecesAreRejoinedPerRow() {
        // Shape of a real ID-card scan: the tail of line 2 sits slightly higher than its start.
        let h: CGFloat = 0.03
        let text = OCRService.joinRows([
            ("I<UTOD231458907<<<<<<<<<<<<<<<", CGRect(x: 0.1, y: 0.30, width: 0.8, height: h)),
            ("<<<<<<<6", CGRect(x: 0.7, y: 0.257, width: 0.2, height: h)),
            ("7408122F1204159UTO<<<<", CGRect(x: 0.1, y: 0.25, width: 0.55, height: h)),
            ("<", CGRect(x: 0.8, y: 0.20, width: 0.02, height: h)),
            ("ERIKSSON<<ANNA<MARIA<", CGRect(x: 0.1, y: 0.20, width: 0.5, height: h)),
        ])
        XCTAssertEqual(text, "I<UTOD231458907<<<<<<<<<<<<<<<\n7408122F1204159UTO<<<< <<<<<<<6\nERIKSSON<<ANNA<MARIA< <")
        let suggestions = suggestFields(documentType: .nationalId, ocrText: text, today: "2026-01-01")
        XCTAssertEqual(suggestions.first { $0.key == "document_number" }?.verified, true, "OCR text:\n\(text)")
        XCTAssertEqual(suggestions.first { $0.key == "given_names" }?.value, "ANNA MARIA")
    }

    func testSmallLabelJoinsTheRowOfItsLargerValue() {
        // Driving licence: a small label bottom-aligned with a large value; the next row sits just below.
        let text = OCRService.joinRows([
            ("15-10-2027", CGRect(x: 0.5, y: 0.40, width: 0.3, height: 0.06)),
            ("Expiry Date", CGRect(x: 0.1, y: 0.40, width: 0.2, height: 0.025)),
            ("Place of Issue", CGRect(x: 0.1, y: 0.32, width: 0.25, height: 0.025)),
        ])
        XCTAssertEqual(text, "Expiry Date 15-10-2027\nPlace of Issue")
    }

    func testDifferentCardsAcrossAttachmentsAreDetected() {
        let td1 = "I<UTOD231458907<<<<<<<<<<<<<<<\n7408122F1204159UTO<<<<<<<<<<<6\nERIKSSON<<ANNA<MARIA<<<<<<<<<<"
        let today: IsoDate = "2026-01-01"
        XCTAssertTrue(OCRService.containsDifferentCards([Fixture.mrz, td1], today: today))
        // Front and back of one card, or the same card twice, is fine.
        XCTAssertFalse(OCRService.containsDifferentCards(["Front side text", td1], today: today))
        XCTAssertFalse(OCRService.containsDifferentCards([td1, td1], today: today))
        // A misread MRZ (failing check digits) doesn't count as another card.
        let misread = td1.replacingOccurrences(of: "D23145890", with: "D23145891")
        XCTAssertFalse(OCRService.containsDifferentCards([td1, misread], today: today))
        // Pages of one PDF are checked one by one too.
        XCTAssertTrue(OCRService.containsDifferentCards([Fixture.mrz + OCRService.pageBreak + td1], today: today))
        XCTAssertFalse(OCRService.containsDifferentCards(["Page one" + OCRService.pageBreak + td1], today: today))
    }

    func testImageImportStripsToJPEGAndRendersForViewer() throws {
        let jpeg = try XCTUnwrap(ImageProcessing.normalizedJPEG(renderPassportPage()))
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
        XCTAssertNotNil(ImageProcessing.displayDocument(jpeg, kind: .image))
        XCTAssertNil(ImageProcessing.normalizedJPEG(Data("not an image".utf8)))
        XCTAssertNil(ImageProcessing.pdfPageCount(Data("not a pdf".utf8)))
    }
}
