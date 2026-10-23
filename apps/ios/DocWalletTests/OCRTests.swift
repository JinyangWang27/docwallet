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
        let text = await OCRService.recognizeText(in: [attachment])
        XCTAssertFalse(text.isEmpty)
        let suggestions = suggestFields(documentType: .passport, ocrText: text, today: "2026-01-01")
        let number = try XCTUnwrap(suggestions.first { $0.key == "document_number" }, "OCR text:\n\(text)")
        XCTAssertEqual(number.value, Fixture.passportNumber)
        XCTAssertTrue(number.verified)
        XCTAssertEqual(suggestions.first { $0.key == "date_of_birth" }?.value, "1974-08-12")
    }

    func testImageImportStripsToJPEGAndRendersForViewer() throws {
        let jpeg = try XCTUnwrap(ImageProcessing.normalizedJPEG(renderPassportPage()))
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
        XCTAssertNotNil(ImageProcessing.displayDocument(jpeg, kind: .image))
        XCTAssertNil(ImageProcessing.normalizedJPEG(Data("not an image".utf8)))
        XCTAssertNil(ImageProcessing.pdfPageCount(Data("not a pdf".utf8)))
    }
}
