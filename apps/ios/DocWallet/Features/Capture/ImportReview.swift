import DocWalletCore
import Observation
import PDFKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// One page in the review: an image, or a page of a PDF.
@Observable
final class ReviewPage: Identifiable {
    let id = UUID()
    let source: Int
    let isPDFPage: Bool
    /// The page as imported. For PDF pages that aren't read by default this starts as a small preview, and is
    /// rendered at full size only when the page is opened or read (see `loadFullSize`), so a long PDF doesn't
    /// keep dozens of full-size pages in memory.
    private(set) var original: CGImage
    /// The PDF and page index to render the full-size page from, while `original` is still a preview.
    @ObservationIgnored private var pendingPDFPage: (data: Data, index: Int)?
    /// Quarter turns clockwise.
    private(set) var turns = 0
    /// Crop corners in the turned image.
    var quad = PageQuad.whole
    /// The original, turned: what the review shows under the corners.
    private(set) var shown: CGImage
    /// Whether text is read from this page.
    var reads: Bool
    /// Automatic straightening has run (or was skipped).
    var prepared = false

    init(source: Int, isPDFPage: Bool, original: CGImage, reads: Bool, pendingPDFPage: (data: Data, index: Int)? = nil) {
        self.source = source
        self.isPDFPage = isPDFPage
        self.original = original
        self.shown = original
        self.reads = reads
        self.pendingPDFPage = pendingPDFPage
    }

    /// Replaces a PDF page's preview with the full-size page. The crop is in relative coordinates, so it carries over.
    func loadFullSize() {
        guard let pending = pendingPDFPage else { return }
        pendingPDFPage = nil
        guard
            let image = ImageProcessing.pdfPageImages(
                pending.data, pages: pending.index..<(pending.index + 1), dimension: ImportReviewModel.pdfPageDimension
            ).first
        else { return }
        original = image
        shown = PageCorrection.rotated(image, quarterTurns: turns)
    }

    func rotateClockwise() {
        apply(turns: turns + 1, quad: quad.turnedClockwise())
    }

    func apply(turns: Int, quad: PageQuad) {
        self.turns = ((turns % 4) + 4) % 4
        self.quad = quad
        shown = PageCorrection.rotated(original, quarterTurns: self.turns)
    }

    var corrected: CGImage { PageCorrection.straightened(shown, quad: quad) }
}

@MainActor
@Observable
final class ImportReviewModel: Identifiable {
    let id = UUID()
    /// PDF pages beyond this aren't offered for reading (they stay in the stored PDF).
    static let maxPDFPages = 30
    /// PDF pages read unless the user chooses otherwise.
    static let defaultReadPDFPages = 4
    /// Longer side, in pixels, of PDF pages rendered for review and reading, and of their small previews.
    static let pdfPageDimension: CGFloat = 1800
    static let pdfPreviewDimension: CGFloat = 240

    let sources: [ImportSource]
    private(set) var pages: [ReviewPage] = []
    var selectedID: UUID?
    private(set) var preparing = false
    /// PDF pages are still being rendered (see `load`).
    private(set) var loading: Bool
    /// Set by Cancel, so a Continue still preparing pages doesn't hand back the imports afterwards.
    private(set) var isCancelled = false

    func cancel() { isCancelled = true }

    /// Photos are shown at once; PDF pages appear once `load` has rendered them.
    init(sources: [ImportSource]) {
        self.sources = sources
        loading = sources.contains { if case .pdf = $0 { true } else { false } }
        for (i, source) in sources.enumerated() {
            if case .image(let image) = source {
                pages.append(ReviewPage(source: i, isPDFPage: false, original: image, reads: true))
            }
        }
        selectedID = pages.first?.id
    }

    /// Renders PDF pages off the main actor: those read by default at full size, the rest as previews until
    /// they are opened or read. Pages keep the order of their sources.
    func load() async {
        guard loading else { return }
        defer { loading = false }
        let pdfs = sources.enumerated().compactMap { i, source -> (Int, Data)? in
            if case .pdf(let data, _) = source { (i, data) } else { nil }
        }
        let (readFirst, maxPages) = (Self.defaultReadPDFPages, Self.maxPDFPages)
        let (fullSize, previewSize) = (Self.pdfPageDimension, Self.pdfPreviewDimension)
        let rendered = await Task.detached(priority: .userInitiated) {
            pdfs.map { i, data in
                let full = ImageProcessing.pdfPageImages(data, pages: 0..<readFirst, dimension: fullSize)
                let previews = ImageProcessing.pdfPageImages(
                    data, pages: full.count..<maxPages, dimension: previewSize)
                return (i, data, full, previews)
            }
        }.value
        guard !isCancelled else { return }
        var bySource: [Int: [ReviewPage]] = [:]
        for (i, data, full, previews) in rendered {
            bySource[i] =
                full.map { ReviewPage(source: i, isPDFPage: true, original: $0, reads: true) }
                + previews.enumerated().map { n, image in
                    ReviewPage(
                        source: i, isPDFPage: true, original: image, reads: false,
                        pendingPDFPage: (data, full.count + n))
                }
        }
        pages = sources.indices.flatMap { i in bySource[i] ?? pages.filter { $0.source == i } }
        if selectedID == nil { selectedID = pages.first?.id }
    }

    var selected: ReviewPage? { pages.first { $0.id == selectedID } ?? pages.first }
    var readCount: Int { pages.filter(\.reads).count }

    /// Straightens every page that will be read: photos get their edges found and cut; every page is turned to
    /// the orientation that reads best. PDF pages keep their whole area (they are usually already flat).
    func prepare(today: IsoDate) async {
        await load()
        preparing = true
        defer { preparing = false }
        for page in pages where !page.prepared && page.reads {
            guard !isCancelled else { return }
            await prepareOne(page, today: today)
        }
    }

    func prepareOne(_ page: ReviewPage, today: IsoDate) async {
        page.loadFullSize()
        let original = page.original
        let isPDF = page.isPDFPage
        let (turns, quad) = await Task.detached(priority: .userInitiated) {
            let edges = isPDF ? nil : PageCorrection.detectEdges(in: original)
            let flat = PageCorrection.straightened(original, quad: edges ?? .whole)
            let turns = PageCorrection.bestQuarterTurns(for: flat, today: today, thorough: !isPDF)
            return (turns, (edges ?? .whole).turned(quarterTurns: turns))
        }.value
        guard !page.prepared else { return }  // the user turned it meanwhile
        page.apply(turns: turns, quad: quad)
        page.prepared = true
    }

    /// The imports to attach. Images are stored as corrected; PDFs are stored unchanged, and only their chosen
    /// pages, corrected, are read.
    func result() -> [ReviewedImport] {
        sources.enumerated().compactMap { i, source in
            let own = pages.filter { $0.source == i }
            switch source {
            case .image:
                guard let page = own.first, let jpeg = ImageProcessing.jpeg(page.corrected) else { return nil }
                return ReviewedImport(
                    kind: .image, data: jpeg, pageCount: 1, ocrImages: page.reads ? [page.corrected] : [])
            case .pdf(let data, let count):
                own.filter(\.reads).forEach { $0.loadFullSize() }
                return ReviewedImport(
                    kind: .pdf, data: data, pageCount: count, ocrImages: own.filter(\.reads).map(\.corrected))
            }
        }
    }
}

/// Review of imported photos and PDF pages before their text is read: turn, crop, and choose pages.
struct ImportReviewView: View {
    @Bindable var model: ImportReviewModel
    let onCancel: () -> Void
    let onDone: ([ReviewedImport]) -> Void
    @State private var finishing = false

    var body: some View {
        VStack(spacing: 0) {
            if let page = model.selected {
                CropEditor(page: page)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        if model.preparing || finishing {
                            Label(finishing ? "Preparing pages…" : "Straightening pages…", systemImage: "wand.and.stars")
                                .font(.footnote.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.regularMaterial, in: Capsule())
                                .padding(.top, 8)
                        }
                    }
                controls(for: page)
            } else if model.loading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if model.pages.count > 1 { pageStrip }
        }
        .background(Color(.secondarySystemBackground))
        .navigationTitle("Review")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    model.cancel()
                    onCancel()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Continue") { finish() }
                    .disabled(model.loading || model.preparing || finishing)
                    .accessibilityIdentifier("reviewContinue")
            }
        }
        .task { await model.prepare(today: ISODay.today) }
    }

    private func controls(for page: ReviewPage) -> some View {
        HStack(spacing: 12) {
            Button {
                page.rotateClockwise()
                page.prepared = true
            } label: {
                Label("Rotate", systemImage: "rotate.right")
            }
            .accessibilityIdentifier("rotatePage")
            Button {
                page.quad = .whole
                page.prepared = true
            } label: {
                Label("Whole Page", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .disabled(page.quad.isWhole)
            .accessibilityHint(Text("Removes the crop"))
            Spacer()
            if model.pages.count > 1 {
                Toggle(isOn: Bindable(page).reads) {
                    Text("Read text")
                }
                .toggleStyle(.button)
                .accessibilityIdentifier("readPage")
            }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    private var pageStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Text is read from \(model.readCount) of \(model.pages.count) pages. Tap a page to review it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(model.pages.enumerated()), id: \.element.id) { n, page in
                        PageThumb(page: page, number: n + 1, isSelected: page.id == model.selected?.id) {
                            page.loadFullSize()
                            model.selectedID = page.id
                            if !page.prepared && page.reads {
                                Task { await model.prepareOne(page, today: ISODay.today) }
                            }
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func finish() {
        finishing = true
        Task {
            // Pages the user switched on later still get straightened before they are read.
            await model.prepare(today: ISODay.today)
            guard !model.isCancelled else { return }
            let result = model.result()
            finishing = false
            onDone(result)
        }
    }
}

private struct PageThumb: View {
    let page: ReviewPage
    let number: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(decorative: page.shown, scale: 1)
                .resizable()
                .scaledToFit()
                .frame(width: 56, height: 72)
                .opacity(page.reads ? 1 : 0.4)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: page.reads ? "text.viewfinder" : "eye.slash")
                        .font(.caption2.weight(.bold))
                        .padding(3)
                        .background(.thinMaterial, in: Circle())
                        .padding(2)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 3)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Page \(number)"))
        .accessibilityValue(page.reads ? Text("Text is read") : Text("Text isn't read"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("reviewPage.\(number)")
    }
}

/// The page with four draggable corners. The area outside them is dimmed.
struct CropEditor: View {
    let page: ReviewPage

    var body: some View {
        GeometryReader { geo in
            let image = page.shown
            let size = CGSize(width: image.width, height: image.height)
            let fit = min(geo.size.width / size.width, geo.size.height / size.height)
            let shown = CGSize(width: size.width * fit, height: size.height * fit)
            let origin = CGPoint(x: (geo.size.width - shown.width) / 2, y: (geo.size.height - shown.height) / 2)
            let point = { (p: CGPoint) in CGPoint(x: origin.x + p.x * shown.width, y: origin.y + p.y * shown.height) }

            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: shown.width, height: shown.height)
                    .offset(x: origin.x, y: origin.y)
                    .accessibilityLabel(Text("Page preview"))
                // Dim outside the crop.
                Path { path in
                    path.addRect(CGRect(origin: origin, size: shown))
                    path.addLines(page.quad.corners.map(point))
                    path.closeSubpath()
                }
                .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
                Path { path in
                    path.addLines(page.quad.corners.map(point))
                    path.closeSubpath()
                }
                .stroke(Color.accentColor, lineWidth: 2)
                .allowsHitTesting(false)
                ForEach(0..<4, id: \.self) { corner in
                    Circle()
                        .fill(Color.accentColor)
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .frame(width: 22, height: 22)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .position(point(page.quad[corner]))
                        .gesture(
                            DragGesture()
                                .onChanged { drag in
                                    var quad = page.quad
                                    quad[corner] = CGPoint(
                                        x: (drag.location.x - origin.x) / shown.width,
                                        y: (drag.location.y - origin.y) / shown.height)
                                    // A corner stops where the crop would cross over itself or get too small.
                                    if quad.isUsable || !page.quad.isUsable { page.quad = quad }
                                    page.prepared = true
                                }
                        )
                        .accessibilityLabel(Text(Self.cornerNames[corner]))
                        .accessibilityHint(Text("Drag to move this corner of the crop"))
                }
            }
        }
    }

    private static let cornerNames: [LocalizedStringResource] = [
        "Top left corner", "Top right corner", "Bottom right corner", "Bottom left corner",
    ]
}
