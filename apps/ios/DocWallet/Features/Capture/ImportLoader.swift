import DocWalletCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A photo or file the user picked, read into memory, before review.
enum ImportSource {
    case image(CGImage)
    case pdf(Data, pageCount: Int)
}

/// What the review hands back for each source: the bytes to store and the pages to read text from.
struct ReviewedImport {
    let kind: AttachmentKind
    let data: Data
    let pageCount: Int
    /// `nil` reads every page as stored.
    let ocrImages: [CGImage]?

    var attachment: DraftAttachment {
        DraftAttachment(kind: kind, label: "", pageCount: pageCount, newData: data, ocrImages: ocrImages)
    }
}

/// Reads picked photos and files into memory for the review. Errors name the file, never its content.
enum ImportLoader {
    static func load(_ items: [PhotosPickerItem]) async -> (sources: [ImportSource], failed: Bool) {
        var sources: [ImportSource] = []
        var failed = false
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self), let image = ImageProcessing.uprightImage(data) {
                sources.append(.image(image))
            } else {
                failed = true
            }
        }
        return (sources, failed)
    }

    static func load(_ urls: [URL]) -> (sources: [ImportSource], failures: [String]) {
        var sources: [ImportSource] = []
        var failures: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                failures.append(String(localized: "\(url.lastPathComponent) couldn't be read."))
                continue
            }
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
                guard let pages = ImageProcessing.pdfPageCount(data), pages > 0 else {
                    failures.append(String(localized: "\(url.lastPathComponent) isn't a readable PDF."))
                    continue
                }
                sources.append(.pdf(data, pageCount: pages))
            } else if let image = ImageProcessing.uprightImage(data) {
                sources.append(.image(image))
            } else {
                failures.append(String(localized: "\(url.lastPathComponent) isn't a supported image."))
            }
        }
        return (sources, failures)
    }

    /// Imports as they are, without the review.
    static func unreviewed(_ sources: [ImportSource]) -> [ReviewedImport] {
        sources.compactMap { source in
            switch source {
            case .image(let image):
                ImageProcessing.jpeg(image).map { ReviewedImport(kind: .image, data: $0, pageCount: 1, ocrImages: nil) }
            case .pdf(let data, let count):
                ReviewedImport(kind: .pdf, data: data, pageCount: count, ocrImages: nil)
            }
        }
    }

    #if DEBUG
        /// UI tests can't drive the Photos picker. With `-uiTestSampleImport` (and an isolated data directory),
        /// "Photos" imports this made-up passport page instead.
        static var usesSample: Bool {
            ProcessInfo.processInfo.arguments.contains("-uiTestSampleImport")
                && ProcessInfo.processInfo.environment["DOCWALLET_DATA_SUFFIX"] != nil
        }

        static func sample() -> [ImportSource] {
            let lines = [
                "PASSPORT  UTOPIA", "Surname ERIKSSON", "Given names ANNA MARIA", "",
                "P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<<<<", "L898902C36UTO7408122F1204159ZE184226B<<<<<10",
            ]
            let font = UIFont.monospacedSystemFont(ofSize: 34, weight: .regular)
            let size = CGSize(width: 1100, height: 600)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let page = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                UIColor(white: 0.97, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                for (i, line) in lines.enumerated() {
                    (line as NSString).draw(
                        at: CGPoint(x: 40, y: 60 + CGFloat(i) * 80),
                        withAttributes: [.font: font, .foregroundColor: UIColor.black])
                }
            }
            guard let cg = page.cgImage else { return [] }
            return [.image(cg)]
        }
    #endif
}
