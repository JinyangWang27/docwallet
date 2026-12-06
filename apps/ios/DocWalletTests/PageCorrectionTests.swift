import DocWalletCore
import PDFKit
import UIKit
import XCTest

@testable import DocWallet

/// The import review's automatic straightening and its result, on synthetic pages.
final class PageCorrectionTests: XCTestCase {
    /// A white page with the fixture MRZ, and a red square in its top left corner.
    private func passportPage() -> CGImage {
        let lines = ["PASSPORT  UTOPIA", "Surname ERIKSSON", ""] + Fixture.mrz.components(separatedBy: "\n")
        let font = UIFont.monospacedSystemFont(ofSize: 34, weight: .regular)
        let size = CGSize(width: 1100, height: 520)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            for (i, line) in lines.enumerated() {
                (line as NSString).draw(
                    at: CGPoint(x: 40, y: 60 + CGFloat(i) * 80),
                    withAttributes: [.font: font, .foregroundColor: UIColor.black])
            }
        }.cgImage!
    }

    private func isRed(_ image: CGImage, x: Int, y: Int) -> Bool {
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // CGContext's origin is the bottom left.
        ctx.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return pixel[0] > 200 && pixel[1] < 80 && pixel[2] < 80
    }

    func testOnlyConvexCropsOfAUsableSizeAreAccepted() {
        XCTAssertTrue(PageQuad.whole.isUsable)
        var quad = PageQuad.whole
        quad[0] = CGPoint(x: 0.2, y: 0.1)
        XCTAssertTrue(quad.isUsable)
        var crossed = PageQuad.whole
        crossed[0] = CGPoint(x: 0.9, y: 0.9)  // top left dragged past the opposite corner
        XCTAssertFalse(crossed.isUsable)
        var tiny = PageQuad.whole
        tiny[1] = CGPoint(x: 0.05, y: 0)  // top edge 5% wide
        XCTAssertFalse(tiny.isUsable)
        XCTAssertTrue(PageQuad.whole.turnedClockwise().isUsable)
    }

    func testRotationTurnsClockwise() {
        let page = passportPage()
        let turned = PageCorrection.rotated(page, quarterTurns: 1)
        XCTAssertEqual(turned.width, page.height)
        XCTAssertEqual(turned.height, page.width)
        // The top left corner moves to the top right.
        XCTAssertTrue(isRed(turned, x: turned.width - 5, y: 5))
        XCTAssertFalse(isRed(turned, x: 5, y: 5))
        let back = PageCorrection.rotated(turned, quarterTurns: 3)
        XCTAssertTrue(isRed(back, x: 5, y: 5))
    }

    func testQuadFollowsTheTurn() {
        let quad = PageQuad(
            topLeft: CGPoint(x: 0.1, y: 0.2), topRight: CGPoint(x: 0.9, y: 0.2), bottomRight: CGPoint(x: 0.9, y: 0.7),
            bottomLeft: CGPoint(x: 0.1, y: 0.7))
        let turned = quad.turnedClockwise()
        XCTAssertEqual(turned.topLeft, CGPoint(x: 1 - 0.7, y: 0.1), "the old bottom left is now top left")
        XCTAssertEqual(quad.turned(quarterTurns: 4), quad)
        XCTAssertEqual(PageQuad.whole.turnedClockwise(), .whole)
        XCTAssertEqual(quad.area, 0.8 * 0.5, accuracy: 0.0001)
        var clamped = quad
        clamped[0] = CGPoint(x: -1, y: 2)
        XCTAssertEqual(clamped.topLeft, CGPoint(x: 0, y: 1), "corners stay on the image")
    }

    func testStraighteningCutsToTheCorners() {
        let page = passportPage()
        let half = PageQuad(
            topLeft: CGPoint(x: 0, y: 0), topRight: CGPoint(x: 0.5, y: 0), bottomRight: CGPoint(x: 0.5, y: 0.5),
            bottomLeft: CGPoint(x: 0, y: 0.5))
        let cut = PageCorrection.straightened(page, quad: half)
        XCTAssertEqual(Double(cut.width), Double(page.width) / 2, accuracy: 3)
        XCTAssertEqual(Double(cut.height), Double(page.height) / 2, accuracy: 3)
        XCTAssertTrue(isRed(cut, x: 5, y: 5), "the top left stays the top left")
        XCTAssertTrue(PageCorrection.straightened(page, quad: .whole) === page)
    }

    func testSidewaysPageIsTurnedUpright() {
        let sideways = PageCorrection.rotated(passportPage(), quarterTurns: 3)
        XCTAssertEqual(PageCorrection.bestQuarterTurns(for: sideways, today: "2026-01-01"), 1)
        XCTAssertEqual(PageCorrection.bestQuarterTurns(for: passportPage(), today: "2026-01-01"), 0)
    }

    @MainActor
    func testReviewStoresCorrectedImagesAndReadsChosenPDFPages() async throws {
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).pdfData { ctx in
            for n in 1...6 {
                ctx.beginPage()
                ("Page \(n)" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 30)])
            }
        }
        let sideways = PageCorrection.rotated(passportPage(), quarterTurns: 3)
        let model = ImportReviewModel(sources: [.pdf(pdf, pageCount: 6), .image(sideways)])
        XCTAssertEqual(model.pages.count, 1, "photos show at once; PDF pages are rendered in the background")
        XCTAssertTrue(model.loading)
        await model.load()
        XCTAssertFalse(model.loading)
        XCTAssertEqual(model.pages.count, 7)
        XCTAssertEqual(model.pages.map(\.source), [0, 0, 0, 0, 0, 0, 1], "pages keep the order of their sources")
        XCTAssertEqual(model.readCount, 1 + ImportReviewModel.defaultReadPDFPages, "every PDF page is offered; the first few read")
        XCTAssertEqual(model.pages[0].original.height, 1800, "pages read by default are rendered in full")
        XCTAssertEqual(model.pages[5].original.height, 240, "the others start as previews")

        await model.prepare(today: "2026-01-01")
        let photo = model.pages[6]
        XCTAssertEqual(photo.shown.width, passportPage().width, "turned upright")
        model.pages[1].reads = false
        model.pages[5].reads = true

        let result = model.result()
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0].kind, .pdf)
        XCTAssertEqual(result[0].data, pdf, "PDFs are stored unchanged")
        XCTAssertEqual(result[0].pageCount, 6)
        XCTAssertEqual(result[0].ocrImages.count, ImportReviewModel.defaultReadPDFPages)
        XCTAssertEqual(result[0].ocrImages.last?.height, 1800, "a page switched on is read at full size")
        XCTAssertEqual(result[1].kind, .image)
        let stored = try XCTUnwrap(UIImage(data: result[1].data)?.cgImage)
        XCTAssertGreaterThan(stored.width, stored.height, "the stored image is the corrected one")

        // The corrected page is what the scan step reads.
        let text = await OCRService.recognizeText(in: [result[1].attachment], today: "2026-01-01")
        XCTAssertEqual(parseMrz(text: text[0], today: "2026-01-01")?.valid, true, text[0])
    }
}

extension PageCorrectionTests {
    func testLineAngleToTurns() {
        XCTAssertEqual(PageCorrection.turns(forLineAngle: 0.05), 0)
        XCTAssertEqual(PageCorrection.turns(forLineAngle: .pi / 2), 1, "running up the page")
        XCTAssertEqual(PageCorrection.turns(forLineAngle: .pi), 2)
        XCTAssertEqual(PageCorrection.turns(forLineAngle: -.pi), 2)
        XCTAssertEqual(PageCorrection.turns(forLineAngle: -.pi / 2), 3, "running down the page")
    }

    func testEveryOrientationIsFound() {
        for turns in 0..<4 {
            let page = PageCorrection.rotated(passportPage(), quarterTurns: turns)
            XCTAssertEqual(PageCorrection.bestQuarterTurns(for: page, today: "2026-01-01"), (4 - turns) % 4, "turned \(turns)")
        }
    }
}
