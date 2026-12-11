import DocWalletCore
import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Plaintext for exporting one document, produced only by `WalletStore.exportContent(for:)`.
struct DocumentExportContent {
    struct Row: Equatable {
        let label: String
        let value: String
    }

    struct Attachment {
        let label: String
        let kind: AttachmentKind
        let data: Data
        /// The version's title, when the document has more than one.
        var version: String? = nil

        /// What each exported page is captioned with: the version (if any), then the page's label.
        var caption: String { [version ?? "", label].filter { !$0.isEmpty }.joined(separator: " · ") }
    }

    let title: String
    let typeName: String
    let holderName: String
    let rows: [Row]
    let attachments: [Attachment]
    /// Attachments left out because their file is missing or damaged.
    let skippedAttachments: Int
    /// Details left out because their encrypted value is damaged.
    let skippedFields: Int
}

/// What an export had to leave out, as counts only (never values or names), or nil when nothing was left out.
enum ExportSkips {
    static func message(attachments: Int, fields: Int) -> String? {
        var lines: [String] = []
        if attachments > 0 {
            lines.append(String(localized: "\(attachments) attachments are missing or damaged and couldn't be included."))
        }
        if fields > 0 {
            lines.append(String(localized: "\(fields) details are damaged and couldn't be included."))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

/// A file handed to the system share sheet straight from memory: nothing is written to `tmp/` by the app.
struct ExportedFile: Identifiable {
    let id = UUID()
    let data: Data
    let name: String
    let type: UTType

    init(data: Data, baseName: String, type: UTType) {
        self.data = data
        self.type = type
        let ext = type.preferredFilenameExtension.map { ".\($0)" } ?? ""
        self.name = Self.safeName(baseName) + ext
    }

    /// File names can't hold path separators or a few characters Files rejects.
    static func safeName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? String(localized: "Document") : cleaned
    }

    static func attachment(_ data: Data, kind: AttachmentKind, documentTitle: String, label: String) -> ExportedFile {
        let base = label.isEmpty ? documentTitle : "\(documentTitle) - \(label)"
        return ExportedFile(data: data, baseName: base, type: kind == .pdf ? .pdf : .jpeg)
    }
}

/// `UIActivityViewController` for an in-memory file, with its file name.
struct ShareSheet: UIViewControllerRepresentable {
    let file: ExportedFile

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let data = file.data
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: file.type) { completion in
            completion(data, nil)
            return nil
        }
        provider.suggestedName = file.name
        // Item providers are handed over through an items configuration, so destinations receive the file.
        return UIActivityViewController(activityItemsConfiguration: UIActivityItemsConfiguration(itemProviders: [provider]))
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Renders a document as an A4 PDF: a details page, then every attachment page in order (all versions, in
/// their order, each page captioned with its version when there are several).
enum DocumentPDF {
    static let pageSize = CGSize(width: 595.2, height: 841.8)  // A4 in points
    static let margin: CGFloat = 48

    static func render(_ content: DocumentExportContent) -> Data {
        let output = PDFDocument()
        append(detailsPDF(content), to: output)
        for attachment in content.attachments {
            switch attachment.kind {
            case .image:
                if let image = UIImage(data: attachment.data) {
                    append(imagePDF(image, caption: attachment.caption, footer: footer), to: output)
                }
            case .pdf:
                if let source = PDFDocument(data: attachment.data) {
                    append(pdfPagesPDF(source, caption: attachment.caption, footer: footer), to: output)
                }
            }
        }
        return output.dataRepresentation() ?? Data()
    }

    private static var footer: String {
        String(localized: "Reference copy from DocWallet. Not an official document.")
    }

    private static func append(_ data: Data, to output: PDFDocument) {
        guard let source = PDFDocument(data: data) else { return }
        for i in 0..<source.pageCount {
            if let page = source.page(at: i) { output.insert(page, at: output.pageCount) }
        }
    }

    private static func detailsPDF(_ content: DocumentExportContent) -> Data {
        let bounds = CGRect(origin: .zero, size: pageSize)
        let width = pageSize.width - 2 * margin
        let bottom = pageSize.height - margin - 24
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            var y = margin
            func newPage() {
                context.beginPage()
                draw(footer, font: .systemFont(ofSize: 8), color: .secondaryLabel,
                     at: CGPoint(x: margin, y: pageSize.height - margin), width: width)
                y = margin
            }
            newPage()
            y += draw(content.title, font: .boldSystemFont(ofSize: 22), color: .label, at: CGPoint(x: margin, y: y), width: width)
            var subtitle = [content.holderName]
            if content.typeName != content.title { subtitle.insert(content.typeName, at: 0) }
            y += 4 + draw(subtitle.joined(separator: " · "), font: .systemFont(ofSize: 13), color: .secondaryLabel,
                          at: CGPoint(x: margin, y: y), width: width)
            y += 20
            let labelFont = UIFont.systemFont(ofSize: 9)
            let valueFont = UIFont.systemFont(ofSize: 13)
            for row in content.rows {
                // Keep a row together when it fits on a page; a longer value continues on the next pages.
                let needed = height(row.label, labelFont, width) + height(row.value, valueFont, width) + 14
                if y + needed > bottom, y > margin { newPage() }
                y += draw(row.label, font: labelFont, color: .secondaryLabel, at: CGPoint(x: margin, y: y), width: width) + 2
                var rest = Substring(row.value)
                while !rest.isEmpty {
                    if bottom - y < valueFont.lineHeight { newPage() }
                    let piece = fittingPrefix(of: rest, font: valueFont, width: width, height: bottom - y)
                    y += draw(String(piece), font: valueFont, color: .label, at: CGPoint(x: margin, y: y), width: width)
                    rest = rest.dropFirst(piece.count).drop { $0 == "\n" }
                }
                y += 12
            }
            if let skipped = ExportSkips.message(attachments: content.skippedAttachments, fields: content.skippedFields) {
                if y + 40 > bottom { newPage() }
                draw(skipped, font: .italicSystemFont(ofSize: 10), color: .secondaryLabel, at: CGPoint(x: margin, y: y + 8),
                     width: width)
            }
        }
    }

    private static func imagePDF(_ image: UIImage, caption: String, footer: String) -> Data {
        let bounds = CGRect(origin: .zero, size: pageSize)
        let width = pageSize.width - 2 * margin
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            var top = margin
            if !caption.isEmpty {
                top += draw(caption, font: .boldSystemFont(ofSize: 13), color: .label, at: CGPoint(x: margin, y: top), width: width) + 8
            }
            draw(footer, font: .systemFont(ofSize: 8), color: .secondaryLabel,
                 at: CGPoint(x: margin, y: pageSize.height - margin), width: width)
            let box = CGRect(x: margin, y: top, width: width, height: pageSize.height - margin - 24 - top)
            image.draw(in: aspectFit(image.size, in: box))
        }
    }

    /// Re-lays every page of an attached PDF onto an A4 page (vector content kept) under a caption, leaving
    /// room for the reference-copy footer.
    private static func pdfPagesPDF(_ source: PDFDocument, caption: String, footer: String) -> Data {
        let bounds = CGRect(origin: .zero, size: pageSize)
        let width = pageSize.width - 2 * margin
        return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            for i in 0..<source.pageCount {
                guard let page = source.page(at: i) else { continue }
                context.beginPage()
                var top = margin
                if !caption.isEmpty {
                    let label = source.pageCount > 1 ? "\(caption) (\(i + 1)/\(source.pageCount))" : caption
                    top += draw(label, font: .boldSystemFont(ofSize: 13), color: .label, at: CGPoint(x: margin, y: top), width: width) + 8
                }
                draw(footer, font: .systemFont(ofSize: 8), color: .secondaryLabel,
                     at: CGPoint(x: margin, y: pageSize.height - margin), width: width)
                let box = CGRect(x: margin, y: top, width: width, height: pageSize.height - margin - 24 - top)
                let media = page.bounds(for: .mediaBox)
                let rotated = page.rotation % 180 == 0 ? media.size : CGSize(width: media.height, height: media.width)
                let target = aspectFit(rotated, in: box)
                let cg = context.cgContext
                cg.saveGState()
                // PDF pages draw bottom-up; flip into the target rectangle, then let PDFKit apply the page's rotation.
                cg.translateBy(x: target.minX, y: target.maxY)
                cg.scaleBy(x: target.width / rotated.width, y: -target.height / rotated.height)
                cg.concatenate(page.transform(for: .mediaBox))
                page.draw(with: .mediaBox, to: cg)
                cg.restoreGState()
            }
        }
    }

    static func aspectFit(_ size: CGSize, in box: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return box }
        let scale = min(box.width / size.width, box.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: box.midX - fitted.width / 2, y: box.minY, width: fitted.width, height: fitted.height)
    }

    /// The longest prefix of `text` that fits in `height`, preferring to break after whitespace.
    static func fittingPrefix(of text: Substring, font: UIFont, width: CGFloat, height: CGFloat) -> Substring {
        if Self.height(String(text), font, width) <= height { return text }
        var low = 1, high = text.count
        while low < high {
            let mid = (low + high + 1) / 2
            if Self.height(String(text.prefix(mid)), font, width) <= height { low = mid } else { high = mid - 1 }
        }
        let prefix = text.prefix(low)
        if let space = prefix.lastIndex(where: \.isWhitespace), prefix.distance(from: prefix.startIndex, to: space) > low / 2 {
            return prefix[...space]
        }
        return prefix
    }

    private static func attributes(_ font: UIFont, _ color: UIColor) -> [NSAttributedString.Key: Any] {
        // Printed on white: resolve dynamic colours in light mode.
        [.font: font, .foregroundColor: color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))]
    }

    private static func height(_ text: String, _ font: UIFont, _ width: CGFloat) -> CGFloat {
        ceil((text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
            attributes: [.font: font], context: nil
        ).height)
    }

    /// Draws wrapped text and returns its height.
    @discardableResult
    private static func draw(_ text: String, font: UIFont, color: UIColor, at point: CGPoint, width: CGFloat) -> CGFloat {
        let h = height(text, font, width)
        (text as NSString).draw(
            with: CGRect(x: point.x, y: point.y, width: width, height: h), options: [.usesLineFragmentOrigin],
            attributes: attributes(font, color), context: nil)
        return h
    }
}
