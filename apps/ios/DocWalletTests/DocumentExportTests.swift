import PDFKit
import UIKit
import XCTest

@testable import DocWallet

final class DocumentExportTests: XCTestCase {
    private func image() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200)).jpegData(withCompressionQuality: 0.8) { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
    }

    private func twoPagePDF() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 200)).pdfData { ctx in
            for i in 1...2 {
                ctx.beginPage()
                ("ATTACHED-PAGE-\(i)" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
            }
        }
    }

    func testPDFHasDetailsPageThenEveryAttachmentPage() throws {
        let content = DocumentExportContent(
            title: "Passport", typeName: "Passport", holderName: "Sam Sample",
            rows: [.init(label: "Passport number", value: "X4820157"), .init(label: "Surname", value: "SAMPLE")],
            attachments: [
                .init(label: "Front", kind: .image, data: image()),
                .init(label: "PDF", kind: .pdf, data: twoPagePDF()),
            ],
            skippedAttachments: 0, skippedFields: 0)
        let pdf = try XCTUnwrap(PDFDocument(data: DocumentPDF.render(content)))
        XCTAssertEqual(pdf.pageCount, 1 + 1 + 2)
        let details = try XCTUnwrap(pdf.page(at: 0)?.string)
        XCTAssertTrue(details.contains("Sam Sample"))
        XCTAssertTrue(details.contains("X4820157"))
        XCTAssertEqual(pdf.page(at: 0)?.bounds(for: .mediaBox).size, DocumentPDF.pageSize, "A4")
        for i in 0..<pdf.pageCount {
            XCTAssertTrue(pdf.page(at: i)?.string?.contains("Reference copy") == true, "page \(i) carries the disclaimer")
            XCTAssertEqual(pdf.page(at: i)?.bounds(for: .mediaBox).size, DocumentPDF.pageSize, "page \(i) is A4")
        }
        XCTAssertTrue(pdf.page(at: 2)?.string?.contains("PDF (1/2)") == true, "attached PDF pages are captioned")
        XCTAssertTrue(pdf.page(at: 3)?.string?.contains("ATTACHED-PAGE-2") == true, "attached content is kept as text")
    }

    func testLongDetailsFlowOntoMorePages() throws {
        let rows = (0..<80).map { DocumentExportContent.Row(label: "Field \($0)", value: "Value \($0)") }
        let content = DocumentExportContent(
            title: "Long", typeName: "Other", holderName: "Sam", rows: rows, attachments: [], skippedAttachments: 0, skippedFields: 0)
        let pdf = try XCTUnwrap(PDFDocument(data: DocumentPDF.render(content)))
        XCTAssertGreaterThan(pdf.pageCount, 1)
        XCTAssertTrue(pdf.string?.contains("Value 79") == true, "nothing is cut off")
    }

    func testOneOversizedValueContinuesOnNextPages() throws {
        let long = (0..<400).map { "word\($0)" }.joined(separator: " ") + " END-MARKER"
        let content = DocumentExportContent(
            title: "Notes", typeName: "Other", holderName: "Sam", rows: [.init(label: "Remarks", value: long)],
            attachments: [], skippedAttachments: 0, skippedFields: 0)
        let pdf = try XCTUnwrap(PDFDocument(data: DocumentPDF.render(content)))
        XCTAssertGreaterThan(pdf.pageCount, 1)
        let text = pdf.string ?? ""
        XCTAssertTrue(text.contains("word0") && text.contains("word399") && text.contains("END-MARKER"), "nothing is lost")
        for i in 0..<pdf.pageCount {
            let page = try XCTUnwrap(pdf.page(at: i))
            let footerTop = DocumentPDF.pageSize.height - DocumentPDF.margin
            // PDF coordinates start at the bottom: text must stay above the footer line.
            let selection = try XCTUnwrap(page.selection(for: page.bounds(for: .mediaBox)))
            for line in selection.selectionsByLine() where !(line.string ?? "").contains("Reference copy") {
                XCTAssertGreaterThan(line.bounds(for: page).minY, DocumentPDF.pageSize.height - footerTop,
                                     "page \(i): text runs into the footer")
            }
        }
    }

    func testExportedFileNames() {
        XCTAssertEqual(ExportedFile(data: Data(), baseName: "Visa: USA/2026", type: .pdf).name, "Visa- USA-2026.pdf")
        XCTAssertEqual(ExportedFile.attachment(Data(), kind: .image, documentTitle: "Passport", label: "Front").name,
                       "Passport - Front.jpeg")
        XCTAssertEqual(ExportedFile.attachment(Data(), kind: .pdf, documentTitle: "Passport", label: "").name, "Passport.pdf")
    }
}
