import DocWalletCore
import PhotosUI
import SwiftData
import SwiftUI

/// Adding a document starts from the paper: scan it, or pick a photo or file, and the type and details are
/// worked out from the text. "Enter manually" (and a scan nothing could be read from) goes to the type list.
struct AddDocumentView: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Holder.createdAt) private var holders: [Holder]
    let preferredHolderID: UUID?

    @State private var step = Step.choose
    @State private var showingScanner = false
    @State private var showingPhotos = false
    @State private var showingImporter = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var errorMessage: String?
    @State private var manualPath = false

    /// Pages read from an import, waiting for a type when none could be worked out.
    struct Pending {
        let attachments: [DraftAttachment]
        let texts: [UUID: String]

        var orderedTexts: [String] { attachments.map { texts[$0.id] ?? "" } }
        var foundText: Bool { orderedTexts.contains { !$0.isEmpty } }
    }

    enum Step {
        case choose
        case working
        case review(ImportReviewModel)
        case pickType(Pending)
        case editor(EditorStart)
    }

    struct EditorStart {
        let draft: DocumentDraft
        let status: AutofillStatus?
        let suggestions: SuggestionResult?
        let detected: Bool
    }

    var body: some View {
        if case .editor(let start) = step {
            DocumentEditorView(
                draft: start.draft, initialStatus: start.status, initialSuggestions: start.suggestions,
                detectedType: start.detected)
        } else {
            NavigationStack {
                Group {
                    switch step {
                    case .choose: chooser
                    case .working: working
                    case .review(let model):
                        ImportReviewView(model: model) {
                            step = .choose
                        } onDone: { reviewed in
                            recognize(reviewed.map(\.attachment))
                        }
                    case .pickType(let pending): typeList(for: pending)
                    case .editor: EmptyView()
                    }
                }
                .navigationDestination(isPresented: $manualPath) {
                    DocumentTypeList(current: nil) { open($0, pending: nil, detected: false) }
                        .navigationTitle("Choose Type")
                        .navigationBarTitleDisplayMode(.inline)
                }
                .toolbar {
                    // The review has its own Cancel, back to the start.
                    if !isReviewing {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    }
                }
            }
            .photosPicker(isPresented: $showingPhotos, selection: $photoItems, maxSelectionCount: 6, matching: .images)
            .onChange(of: photoItems) { _, items in loadPhotos(items) }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) {
                loadFiles($0)
            }
            .fullScreenCover(isPresented: $showingScanner) {
                DocumentScannerView { pages in
                    showingScanner = false
                    let attachments = pages.map {
                        DraftAttachment(kind: .image, label: "", pageCount: 1, newData: $0)
                    }
                    if !attachments.isEmpty { recognize(attachments) }
                } onCancel: {
                    showingScanner = false
                }
                .ignoresSafeArea()
            }
            .alert("Something Went Wrong", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var isReviewing: Bool {
        if case .review = step { true } else { false }
    }

    // MARK: Steps

    private var chooser: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Start with the document")
                        .font(.title2.bold())
                    Text("Scan it or pick a photo or PDF. DocWallet reads it on this device, works out the type and fills in the details for you to check.")
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)

                SourceTile(
                    title: "Scan with Camera", subtitle: DocumentScannerView.isSupported
                        ? "Best results: edges and glare are corrected for you."
                        : "Camera scanning isn't available on this device.",
                    systemImage: "doc.viewfinder", prominent: true
                ) { showingScanner = true }
                .disabled(!DocumentScannerView.isSupported)
                .accessibilityIdentifier("add.scan")

                HStack(spacing: 12) {
                    SourceTile(title: "Photos", subtitle: nil, systemImage: "photo.on.rectangle") { pickPhotos() }
                        .accessibilityIdentifier("add.photos")
                    SourceTile(title: "Files", subtitle: nil, systemImage: "folder") { showingImporter = true }
                        .accessibilityIdentifier("add.files")
                }

                Button {
                    manualPath = true
                } label: {
                    Label("Enter Manually", systemImage: "keyboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .accessibilityIdentifier("add.manual")

                Label("Nothing leaves this device. Scans and files are encrypted when you save.", systemImage: "lock.shield")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Add Document")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var working: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text("Reading the document…").font(.headline)
            Text("This happens on this device.").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Add Document")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("readingDocument")
    }

    private func typeList(for pending: Pending) -> some View {
        DocumentTypeList(
            current: nil,
            note: pending.foundText
                ? Text("DocWallet couldn't tell what kind of document this is. Choose its type, and the details it can read will be filled in.")
                : Text("No text could be read. Choose the type and enter the details; the scan is still attached.")
        ) { open($0, pending: pending, detected: false) }
        .navigationTitle("Choose Type")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Actions

    private func pickPhotos() {
        #if DEBUG
            if ImportLoader.usesSample {
                received(ImportLoader.sample())
                return
            }
        #endif
        showingPhotos = true
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        step = .working
        Task {
            let (sources, failed) = await ImportLoader.load(items)
            photoItems = []
            if failed { errorMessage = String(localized: "One of the photos couldn't be read.") }
            received(sources)
        }
    }

    private func loadFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        let (sources, failures) = ImportLoader.load(urls)
        if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
        received(sources)
    }

    /// Photos and files, read into memory, go to the review (turn, crop, choose pages) before their text is read.
    /// Camera scans skip it: the scanner has its own review.
    private func received(_ sources: [ImportSource]) {
        step = sources.isEmpty ? .choose : .review(ImportReviewModel(sources: sources))
    }

    /// Reads every page, then opens the editor for the detected type, or the type list when there is none.
    private func recognize(_ attachments: [DraftAttachment]) {
        step = .working
        Task {
            let today = ISODay.today
            let texts = await OCRService.texts(for: attachments, cached: [:], today: today)
            let pending = Pending(attachments: attachments, texts: texts)
            if let detection = detectDocumentType(ocrText: pending.orderedTexts.joined(separator: "\n"), today: today) {
                open(detection.documentType, pending: pending, detected: true)
            } else {
                step = .pickType(pending)
            }
        }
    }

    private func open(_ type: DocumentType, pending: Pending?, detected: Bool) {
        let preferred = holders.first { $0.id == preferredHolderID }?.id
        let draft = DocumentDraft(
            type: type, holderID: preferred ?? holders.first?.id,
            defaultReminderDays: AppSettings.defaultReminderDays(for: type))
        var status: AutofillStatus?
        var suggestions: SuggestionResult?
        if let pending {
            for var attachment in pending.attachments {
                attachment.label = draft.nextAttachmentLabel(for: attachment.kind)
                draft.attachments.append(attachment)
            }
            draft.recognizedTexts = pending.texts
            let result = OCRService.suggestions(texts: pending.orderedTexts, for: type, today: ISODay.today)
            if result.differentCards {
                suggestions = result
            } else {
                let (filled, skipped) = draft.autofill(result.suggestions, holders: holders)
                status = AutofillStatus(filled: filled, skipped: skipped, foundText: result.foundText)
            }
        }
        step = .editor(EditorStart(draft: draft, status: status, suggestions: suggestions, detected: detected))
    }
}

/// A large button for one way of adding a document.
private struct SourceTile: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    let systemImage: String
    var prominent = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    /// A disabled tile (no camera) is drawn plain, so its explanation stays readable.
    private var filled: Bool { prominent && isEnabled }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: systemImage)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(filled ? AnyShapeStyle(.white) : (isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .opacity(0.85)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .foregroundStyle(filled ? AnyShapeStyle(.white) : (isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(filled ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color(.secondarySystemGroupedBackground)))
            }
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// All document types: the common ones first, then the rest by category, with search.
struct DocumentTypeList: View {
    let current: DocumentType?
    var note: Text?
    let onPick: (DocumentType) -> Void
    @State private var search = ""

    private static let common: [DocumentType] = commonDocumentTypes()

    private var matches: [DocumentType] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return DocumentType.all.filter { type in
            [type.localizedName, type.template.name, type.category.localizedName].contains {
                $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    var body: some View {
        List {
            if let note, search.isEmpty {
                Section { note.font(.subheadline).foregroundStyle(.secondary) }
            }
            if search.isEmpty {
                Section("Common") {
                    ForEach(Self.common) { row($0) }
                }
                ForEach(DocumentCategory.all) { category in
                    let types = DocumentType.all.filter { $0.category == category && !Self.common.contains($0) }
                    if !types.isEmpty {
                        Section(category.localizedName) {
                            ForEach(types) { row($0) }
                        }
                    }
                }
            } else if matches.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                ForEach(matches) { row($0) }
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search types")
    }

    private func row(_ type: DocumentType) -> some View {
        Button {
            onPick(type)
        } label: {
            HStack(spacing: 12) {
                DocumentIcon(type: type, size: 32)
                Text(type.localizedName).foregroundStyle(.primary)
                Spacer()
                if type == current {
                    Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
                }
            }
        }
        .accessibilityAddTraits(type == current ? .isSelected : [])
        .accessibilityIdentifier("type.\(type.rawValue)")
    }
}
