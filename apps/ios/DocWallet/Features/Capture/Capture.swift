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

/// On-device text recognition with Vision. No models are bundled.
enum OCRService {
    static let maxPDFPages = 4

    static func recognizeText(in attachments: [DraftAttachment]) async -> String {
        await Task.detached(priority: .userInitiated) {
            attachments.flatMap(images(from:)).map(recognize).joined(separator: "\n")
        }.value
    }

    private static func images(from attachment: DraftAttachment) -> [CGImage] {
        guard let data = attachment.newData else { return [] }
        switch attachment.kind {
        case .image:
            return UIImage(data: data)?.cgImage.map { [$0] } ?? []
        case .pdf:
            guard let pdf = PDFDocument(data: data) else { return [] }
            return (0..<min(pdf.pageCount, maxPDFPages)).compactMap { i in
                guard let page = pdf.page(at: i) else { return nil }
                let bounds = page.bounds(for: .mediaBox)
                let scale = 2000 / max(bounds.width, bounds.height, 1)
                return page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox).cgImage
            }
        }
    }

    /// Lines ordered top to bottom.
    private static func recognize(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Language correction "fixes" MRZ fillers and document numbers into words.
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            return ""
        }
        return (request.results ?? [])
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            .compactMap { $0.topCandidates(1).first?.string }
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

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .systemGroupedBackground
        view.document = document
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
}
