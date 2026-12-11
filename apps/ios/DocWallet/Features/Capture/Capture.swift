import DocWalletCore
import PDFKit
import SwiftUI
import UIKit
import Vision
import VisionKit

/// In-memory image/PDF handling for imports. Nothing here writes to disk.
enum ImageProcessing {
    static let maxDimension: CGFloat = 2600

    /// Re-encodes as JPEG, which drops EXIF/GPS metadata, and limits the size.
    static func normalizedJPEG(_ data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        return normalizedJPEG(image)
    }

    static func normalizedJPEG(_ image: UIImage) -> Data? {
        let size = image.size
        let scale = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: 0.85)
    }

    static func pdfPageCount(_ data: Data) -> Int? { PDFDocument(data: data)?.pageCount }

    /// Renders PDF pages (those in `pages` that exist) to images in memory, the longer side `dimension` pixels.
    static func pdfPageImages(_ data: Data, pages: Range<Int>, dimension: CGFloat = 2000) -> [CGImage] {
        guard let pdf = PDFDocument(data: data) else { return [] }
        return pages.clamped(to: 0..<pdf.pageCount).compactMap { i in
            guard let page = pdf.page(at: i) else { return nil }
            let bounds = page.bounds(for: .mediaBox)
            let scale = dimension / max(bounds.width, bounds.height, 1)
            return page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
                .cgImage
        }
    }

    /// Upright pixels of an image file (EXIF orientation applied), for the import review.
    static func uprightImage(_ data: Data) -> CGImage? {
        guard let jpeg = normalizedJPEG(data), let image = UIImage(data: jpeg) else { return nil }
        return image.cgImage
    }

    static func jpeg(_ image: CGImage) -> Data? { normalizedJPEG(UIImage(cgImage: image)) }

    /// Renders an attachment for display. Images become a single-page PDF so one zoomable viewer handles both.
    static func displayDocument(_ data: Data, kind: AttachmentKind) -> PDFDocument? {
        switch kind {
        case .pdf:
            return PDFDocument(data: data)
        case .image:
            guard let image = UIImage(data: data), let page = PDFPage(image: image) else { return nil }
            let doc = PDFDocument()
            doc.insert(page, at: 0)
            return doc
        }
    }
}

struct SuggestionResult: Identifiable {
    let id = UUID()
    let suggestions: [FieldSuggestion]
    let foundText: Bool
    var differentCards = false
}

/// What the automatic fill after a scan did, shown under the scans.
struct AutofillStatus {
    let filled: Int
    let skipped: Int
    let foundText: Bool

    var isWarning: Bool { filled == 0 || skipped > 0 }

    @ViewBuilder var label: some View {
        if filled == 0 && skipped == 0 {
            Label(
                foundText
                    ? "Text was found, but nothing matched this document type. Enter the details manually."
                    : "No text was found. Try a sharper, well-lit scan, or enter the details manually.",
                systemImage: "text.viewfinder")
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if filled > 0 {
                    Label("Filled \(filled) details from the scan. Check each one against your document.",
                          systemImage: "text.viewfinder")
                }
                if skipped > 0 {
                    Label("\(skipped) scanned details differ from what you entered and weren't used. Tap Suggest Details from Scan to compare.",
                          systemImage: "exclamationmark.triangle")
                }
            }
        }
    }
}

/// On-device text recognition with Vision. No models are bundled.
enum OCRService {
    static let maxPDFPages = 4
    /// Between the pages of one attachment's text, so `containsDifferentCards` can check each page. A form feed
    /// on a line of its own, which the core reads as an empty line.
    static let pageBreak = "\n\u{0C}\n"

    /// One text per attachment, so cards from different attachments can be told apart.
    ///
    /// Each page is read for Latin text first, which reads MRZs and numbers best. A page without an MRZ is read
    /// again for Simplified Chinese (names and labels on Chinese ID cards and licences), and that text is added
    /// after the first, so values found in both come from the Latin pass.
    static func recognizeText(in attachments: [DraftAttachment], today: IsoDate) async -> [String] {
        await Task.detached(priority: .userInitiated) {
            attachments.map { attachment in
                images(from: attachment).map { image in
                    let latin = recognize(image, languages: ["en-US"])
                    guard parseMrz(text: latin, today: today) == nil else { return latin }
                    let chinese = recognize(image, languages: ["zh-Hans", "en-US"])
                    return [latin, chinese].filter { !$0.isEmpty }.joined(separator: "\n")
                }
                .filter { !$0.isEmpty }  // a blank page adds no text, not even a page break
                .joined(separator: pageBreak)
            }
        }.value
    }

    /// Suggestions from texts already recognised, one per attachment: refuses to mix different cards, then lets
    /// the core suggest fields for the document type.
    static func suggestions(texts: [String], for type: DocumentType, today: IsoDate) -> SuggestionResult {
        let text = texts.joined(separator: "\n")
        let differentCards = containsDifferentCards(texts, today: today)
        let suggestions = differentCards ? [] : suggestFields(documentType: type, ocrText: text, today: today)
        return SuggestionResult(suggestions: suggestions, foundText: !text.isEmpty, differentCards: differentCards)
    }

    /// Text of each attachment, by id: `cached` texts are reused, the rest are recognised now.
    static func texts(
        for attachments: [DraftAttachment], cached: [UUID: String], today: IsoDate
    ) async -> [UUID: String] {
        let missing = attachments.filter { cached[$0.id] == nil }
        let read = await recognizeText(in: missing, today: today)
        var all = cached.filter { id, _ in attachments.contains { $0.id == id } }
        for (attachment, text) in zip(missing, read) { all[attachment.id] = text }
        return all
    }

    /// True when attachments, or pages of one attachment, hold verified MRZs of different cards, so suggestions
    /// would mix them up.
    static func containsDifferentCards(_ texts: [String], today: IsoDate) -> Bool {
        let cards = texts.flatMap { $0.components(separatedBy: pageBreak) }
            .compactMap { parseMrz(text: $0, today: today) }
            .filter(\.valid)
            .map { "\($0.issuingCountry) \($0.documentNumber)" }
        return Set(cards).count > 1
    }

    private static func images(from attachment: DraftAttachment) -> [CGImage] {
        if let chosen = attachment.ocrImages { return chosen }
        guard let data = attachment.newData else { return [] }
        switch attachment.kind {
        case .image:
            return UIImage(data: data)?.cgImage.map { [$0] } ?? []
        case .pdf:
            return ImageProcessing.pdfPageImages(data, pages: 0..<maxPDFPages)
        }
    }

    /// Lines ordered top to bottom.
    private static func recognize(_ image: CGImage, languages: [String]) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        // Language correction "fixes" MRZ fillers and document numbers into words.
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            return ""
        }
        return joinRows((request.results ?? []).compactMap { o in
            o.topCandidates(1).first.map { ($0.string, o.boundingBox) }
        })
    }

    /// Vision splits long runs of MRZ fillers into separate pieces, and returns small labels apart from the
    /// larger value beside them, so pieces on the same row (Vision coordinates: origin bottom-left) are
    /// rejoined left to right, rows top to bottom. Same row: they overlap by at least half the smaller height.
    static func joinRows(_ pieces: [(text: String, box: CGRect)]) -> String {
        var rows: [[(text: String, box: CGRect)]] = []
        for piece in pieces.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let first = rows.last?.first,
               min(first.box.maxY, piece.box.maxY) - max(first.box.minY, piece.box.minY)
                   >= min(first.box.height, piece.box.height) / 2 {
                rows[rows.count - 1].append(piece)
            } else {
                rows.append([piece])
            }
        }
        return rows
            .map { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ") }
            .joined(separator: "\n")
    }
}

/// VisionKit document camera. Pages are returned as metadata-free JPEG data in memory.
struct DocumentScannerView: UIViewControllerRepresentable {
    static var isSupported: Bool { VNDocumentCameraViewController.isSupported }

    var onFinish: ([Data]) -> Void
    var onCancel: () -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentScannerView
        init(_ parent: DocumentScannerView) { self.parent = parent }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            parent.onFinish((0..<scan.pageCount).compactMap { ImageProcessing.normalizedJPEG(scan.imageOfPage(at: $0)) })
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { parent.onCancel() }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            parent.onCancel()
        }
    }
}

struct PDFKitView: UIViewRepresentable {
    let document: PDFDocument
    var background: UIColor = .systemGroupedBackground
    /// One page at a time, swiped sideways (the full-screen show mode).
    var singlePage = false
    /// The page shown first.
    var startPage = 0

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = singlePage ? .singlePage : .singlePageContinuous
        if singlePage { view.usePageViewController(true) }
        view.backgroundColor = background
        view.document = document
        if startPage > 0, let page = document.page(at: startPage) {
            // After the first layout pass, or the page view controller ignores it.
            DispatchQueue.main.async { view.go(to: page) }
        }
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}
