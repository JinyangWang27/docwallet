import DocWalletCore
import PDFKit
import PhotosUI
import SwiftUI

// Versions of a document: the same facts on several sets of pages (the original, attestation stickers, a
// translation…). Fields stay on the document; a version is pages plus a kind, a language and a label.

/// Chips that switch between a document's versions: kind and language, e.g. "Translation · العربية".
struct VersionChips: View {
    let versions: [DocumentVersion]
    @Binding var selection: UUID?
    /// On the black of the full-screen show mode.
    var onDark = false

    var body: some View {
        // Wrapped, not scrolled: every version stays in view, at any text size.
        FlowLayout(spacing: 8) {
            ForEach(Array(versions.enumerated()), id: \.element.id) { index, version in
                chip(version, index: index)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Versions"))
    }

    private func chip(_ version: DocumentVersion, index: Int) -> some View {
        let selected = version.id == selection
        return Button {
            selection = version.id
        } label: {
            HStack(spacing: 6) {
                Image(systemName: version.kind.symbol).imageScale(.small)
                Text(VersionTitle.text(kind: version.kind, language: version.language, label: ""))
            }
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .lineLimit(2)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .foregroundStyle(foreground(selected))
                .background(background(selected), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(version.accessibilityTitle))
        .accessibilityValue(Text("\(version.pageCount) pages"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("\(onDark ? "shownVersion" : "version").\(index)")
    }

    private func foreground(_ selected: Bool) -> AnyShapeStyle {
        // On the accent, the background colour reads in both modes (the accent is lighter in dark mode).
        if selected { return AnyShapeStyle(onDark ? Color.black : Color(.systemBackground)) }
        return onDark ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary)
    }

    private func background(_ selected: Bool) -> AnyShapeStyle {
        if selected { return onDark ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.accentColor) }
        return onDark ? AnyShapeStyle(Color.white.opacity(0.2)) : AnyShapeStyle(Color(.tertiarySystemFill))
    }
}

/// Lays out its children in rows, wrapping to the next row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for (index, size) in row.items {
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [(Int, CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if size.width != subviews[index].sizeThatFits(.unspecified).width {
                size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append((index, size))
            rows[rows.count - 1] = row
        }
        return rows
    }
}

// MARK: Kind, language and label

/// The editable description of a version: kind, language and an optional label. Shared by adding and editing.
struct VersionDescriptionSections: View {
    @Binding var kind: VersionKind
    @Binding var language: String?
    @Binding var label: String

    var body: some View {
        Section {
            Picker("Kind", selection: $kind) {
                ForEach(VersionKind.all) { kind in
                    Label(kind.localizedName, systemImage: kind.symbol).tag(kind)
                }
            }
            .accessibilityIdentifier("versionKind")
            NavigationLink {
                LanguagePickerView(selection: $language)
            } label: {
                LabeledContent("Language") {
                    Text(language.map(LanguageNames.localized) ?? String(localized: "Not set"))
                }
            }
            .accessibilityIdentifier("versionLanguage")
            LabeledContent("Label (optional)") {
                TextField("Label (optional)", text: $label, prompt: Text("e.g. MOFA attestation"))
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("versionLabel")
            }
        } footer: {
            Text("The details of the document are shared by all its versions.")
        }
    }
}

/// A short list of the languages documents are usually in, "Not set", and every other language under "Other".
struct LanguagePickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var selection: String?
    @State private var showingAll = false

    private var shortList: [String] {
        var list = LanguageNames.common
        if let selection, !list.contains(selection) { list.insert(selection, at: 0) }
        return list
    }

    var body: some View {
        List {
            Section {
                row(nil)
            }
            Section("Common") {
                ForEach(shortList, id: \.self) { row($0) }
            }
            Section {
                Button("Other Language…") { showingAll = true }
                    .accessibilityIdentifier("language.other")
            }
        }
        .navigationTitle("Language")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingAll) {
            NavigationStack {
                AllLanguagesList(selection: selection) { picked in
                    selection = picked
                    showingAll = false
                    dismiss()
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showingAll = false } }
                }
            }
        }
    }

    private func row(_ tag: String?) -> some View {
        Button {
            selection = tag
            dismiss()
        } label: {
            LanguageRow(tag: tag, selected: tag == selection)
        }
        .accessibilityIdentifier("language.\(tag ?? "none")")
    }
}

private struct LanguageRow: View {
    let tag: String?
    let selected: Bool

    var body: some View {
        HStack {
            if let tag {
                VStack(alignment: .leading, spacing: 2) {
                    Text(LanguageNames.localized(tag)).foregroundStyle(.primary)
                    let native = LanguageNames.native(tag)
                    if native != LanguageNames.localized(tag) {
                        Text(native).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Not set").foregroundStyle(.primary)
            }
            Spacer()
            if selected { Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true) }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct AllLanguagesList: View {
    let selection: String?
    let onPick: (String) -> Void
    @State private var search = ""
    private let all = LanguageNames.all

    private var matches: [String] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return all }
        return all.filter { tag in
            [LanguageNames.localized(tag), LanguageNames.native(tag), tag].contains {
                $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }

    var body: some View {
        List(matches, id: \.self) { tag in
            Button { onPick(tag) } label: { LanguageRow(tag: tag, selected: tag == selection) }
                .accessibilityIdentifier("language.\(tag)")
        }
        .overlay { if matches.isEmpty { ContentUnavailableView.search(text: search) } }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search languages")
        .navigationTitle("Other Language")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Adding a version

/// "Add Version…": pages from the camera, Photos or Files (photos and files go through the same review as a
/// new document), then the kind, language and label. The pages are never read for details: the document's
/// fields and type stay exactly as they are.
struct AddVersionView: View {
    @Environment(WalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let document: WalletDocument
    let onAdded: (DocumentVersion) -> Void

    @State private var pages: [DraftAttachment] = []
    @State private var reviewing: ImportReviewModel?
    @State private var kind = VersionKind.translation
    @State private var language: String?
    @State private var label = ""
    @State private var showingScanner = false
    @State private var showingPhotos = false
    @State private var showingImporter = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var confirmDiscard = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if pages.isEmpty {
                        Text("Add the pages of this version: scan them, or choose photos or files.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach($pages) { $page in
                        HStack {
                            Image(systemName: page.kind == .pdf ? "doc.richtext" : "photo").foregroundStyle(.secondary)
                            TextField("Label", text: $page.label)
                            if page.kind == .pdf {
                                Text("\(page.pageCount) pages").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { pages.remove(atOffsets: $0) }
                    .onMove { pages.move(fromOffsets: $0, toOffset: $1) }
                    sourceButtons
                } header: {
                    Text("Pages")
                } footer: {
                    Text("These pages are stored encrypted on this device. They aren't read for details.")
                }
                VersionDescriptionSections(kind: $kind, language: $language, label: $label)
            }
            .navigationTitle("Add Version")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(!pages.isEmpty)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if pages.isEmpty { dismiss() } else { confirmDiscard = true } }
                        .accessibilityIdentifier("cancelVersion")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(pages.isEmpty || loading)
                        .accessibilityIdentifier("saveVersion")
                }
            }
            .confirmationDialog("Discard this version?", isPresented: $confirmDiscard) {
                Button("Discard Pages", role: .destructive) { dismiss() }
            }
            .alert("Something Went Wrong", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .photosPicker(isPresented: $showingPhotos, selection: $photoItems, maxSelectionCount: 10, matching: .images)
        .onChange(of: photoItems) { _, items in loadPhotos(items) }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) {
            loadFiles($0)
        }
        .fullScreenCover(isPresented: $showingScanner) {
            DocumentScannerView { scans in
                showingScanner = false
                append(scans.map { DraftAttachment(kind: .image, label: "", pageCount: 1, newData: $0) })
            } onCancel: {
                showingScanner = false
            }
            .ignoresSafeArea()
        }
        .sheet(item: $reviewing) { model in
            NavigationStack {
                ImportReviewView(model: model) {
                    reviewing = nil
                } onDone: { reviewed in
                    reviewing = nil
                    append(reviewed.map(\.attachment))
                }
            }
            .interactiveDismissDisabled()
        }
    }

    private var sourceButtons: some View {
        Group {
            if DocumentScannerView.isSupported {
                Button { showingScanner = true } label: { Label("Scan with Camera", systemImage: "doc.viewfinder") }
                    .accessibilityIdentifier("addVersion.scan")
            }
            Button { pickPhotos() } label: {
                HStack {
                    Label("Choose from Photos", systemImage: "photo.on.rectangle")
                    if loading {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .accessibilityIdentifier("addVersion.photos")
            Button { showingImporter = true } label: { Label("Import from Files", systemImage: "folder") }
                .accessibilityIdentifier("addVersion.files")
        }
        .disabled(loading)
    }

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
        loading = true
        Task {
            defer { loading = false }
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

    private func received(_ sources: [ImportSource]) {
        guard !sources.isEmpty else { return }
        reviewing = ImportReviewModel(sources: sources)
    }

    /// Labels follow the pages already added: front, back, then numbered.
    private func append(_ new: [DraftAttachment]) {
        for var page in new {
            page.ocrImages = []  // never read; don't keep full-size page images in memory
            let images = pages.filter { $0.kind == .image }.count
            page.label =
                page.kind == .pdf
                ? String(localized: "PDF")
                : images == 0 ? String(localized: "Front") : images == 1 ? String(localized: "Back") : String(localized: "Page \(images + 1)")
            pages.append(page)
        }
    }

    private func save() {
        do {
            let version = try store.addVersion(to: document, kind: kind, language: language, label: label, pages: pages)
            onAdded(version)
            dismiss()
        } catch {
            errorMessage = String(localized: "The version couldn't be saved. Nothing was changed.")
        }
    }
}

// MARK: Managing versions

/// Edit the kind, language or label of each version, put them in order, or delete one with its pages.
struct ManageVersionsView: View {
    @Environment(WalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let document: WalletDocument
    @State private var deleting: DocumentVersion?
    @State private var errorMessage: String?

    private var versions: [DocumentVersion] { document.sortedVersions }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(versions) { version in
                        NavigationLink {
                            EditVersionView(version: version)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(version.title)
                                    Text("\(version.pageCount) pages").font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: version.kind.symbol)
                            }
                        }
                        .accessibilityIdentifier("manageVersion.\(version.sortIndex)")
                        .deleteDisabled(versions.count < 2)
                    }
                    .onMove(perform: move)
                    .onDelete { offsets in deleting = offsets.first.map { versions[$0] } }
                } footer: {
                    Text("A document keeps at least one version. Deleting a version removes its pages from this device.")
                }
            }
            .navigationTitle("Versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { EditButton().accessibilityIdentifier("reorderVersions") }
            }
            .confirmationDialog(
                deleting.map { Text("Delete \($0.title)?") } ?? Text(verbatim: ""),
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                titleVisibility: .visible, presenting: deleting
            ) { version in
                Button("Delete Version", role: .destructive) { delete(version) }
                    .accessibilityIdentifier("confirmDeleteVersion")
            } message: { version in
                Text("Its \(version.pageCount) pages will be removed from this device. The details stay.")
            }
            .alert("Something Went Wrong", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func move(_ source: IndexSet, _ destination: Int) {
        var ids = versions.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        do { try store.reorderVersions(of: document, ids) } catch {
            errorMessage = String(localized: "The versions couldn't be reordered.")
        }
    }

    private func delete(_ version: DocumentVersion) {
        deleting = nil
        do {
            try store.deleteVersion(version)
            if document.versions.count < 2 { dismiss() }
        } catch {
            errorMessage = String(localized: "The version couldn't be deleted.")
        }
    }
}

struct EditVersionView: View {
    @Environment(WalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let version: DocumentVersion
    @State private var kind: VersionKind
    @State private var language: String?
    @State private var label: String
    @State private var failed = false

    init(version: DocumentVersion) {
        self.version = version
        _kind = State(initialValue: version.kind)
        _language = State(initialValue: version.language)
        _label = State(initialValue: version.label)
    }

    var body: some View {
        Form {
            VersionDescriptionSections(kind: $kind, language: $language, label: $label)
        }
        .navigationTitle("Edit Version")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    do {
                        try store.updateVersion(version, kind: kind, language: language, label: label)
                        dismiss()
                    } catch {
                        failed = true
                    }
                }
                .accessibilityIdentifier("saveVersionChanges")
            }
        }
        .alert("The version couldn't be saved.", isPresented: $failed) { Button("OK", role: .cancel) {} }
    }
}

// MARK: Full-screen show mode

/// The pages of one version, decrypted in memory, as one document to page through.
struct VersionPages {
    let versionID: UUID
    let document: PDFDocument
    /// Where each attachment's pages start, to open on a chosen one.
    let firstPage: [UUID: Int]

    @MainActor
    static func load(_ version: DocumentVersion, from store: WalletStore, method: AuthMethod = .biometrics) async throws -> VersionPages {
        let pages = try await store.versionPages(version, method: method)
        let combined = PDFDocument()
        var firstPage: [UUID: Int] = [:]
        for (attachment, data) in pages {
            guard let pdf = ImageProcessing.displayDocument(data, kind: attachment.kind) else { continue }
            firstPage[attachment.id] = combined.pageCount
            for i in 0..<pdf.pageCount {
                if let page = pdf.page(at: i) { combined.insert(page, at: combined.pageCount) }
            }
        }
        guard combined.pageCount > 0 || version.attachments.isEmpty else { throw VaultError.corrupted }
        return VersionPages(versionID: version.id, document: combined, firstPage: firstPage)
    }
}

struct VersionPresentation: Identifiable {
    let id = UUID()
    let pages: VersionPages
    var startAttachment: UUID?
}

/// A version's pages filling the screen on black, for showing them at a counter: the screen is brightened and
/// kept awake while it shows, and both are put back when it closes. With several versions, chips at the top
/// switch between them. Tap to show or hide the controls.
struct VersionPresenter: View {
    @Environment(WalletStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let document: WalletDocument
    @State private var pages: VersionPages
    @State private var selection: UUID?
    @State private var startPage: Int
    @State private var showsControls = true
    @State private var savedBrightness: CGFloat?
    @State private var failed = false

    init(document: WalletDocument, presentation: VersionPresentation) {
        self.document = document
        _pages = State(initialValue: presentation.pages)
        _selection = State(initialValue: presentation.pages.versionID)
        _startPage = State(initialValue: presentation.startAttachment.flatMap { presentation.pages.firstPage[$0] } ?? 0)
    }

    private var current: DocumentVersion? { document.versions.first { $0.id == pages.versionID } }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            if pages.document.pageCount > 0 {
                PDFKitView(document: pages.document, background: .black, singlePage: true, startPage: startPage)
                    .id(pages.versionID)
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation { showsControls.toggle() } }
                    .accessibilityLabel(Text(current?.accessibilityTitle ?? String(localized: "Attachment")))
            } else {
                Text(failed ? "These pages couldn't be opened." : "No pages")
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if showsControls {
                HStack(alignment: .center, spacing: 12) {
                    if document.versions.count > 1 {
                        VersionChips(versions: document.sortedVersions, selection: $selection, onDark: true)
                    } else {
                        Spacer()
                    }
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.white.opacity(0.2), in: Circle())
                    }
                    .accessibilityLabel(Text("Close"))
                    .accessibilityIdentifier("closeFullScreen")
                }
                .padding()
                .transition(.opacity)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onChange(of: selection) { _, id in switchTo(id) }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            let screen = UIScreen.main
            savedBrightness = screen.brightness
            screen.brightness = 1
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if let savedBrightness { UIScreen.main.brightness = savedBrightness }
        }
    }

    /// Decrypts the chosen version's pages (the session is unlocked while this shows; locking closes it).
    private func switchTo(_ id: UUID?) {
        guard let id, id != pages.versionID, let version = document.versions.first(where: { $0.id == id }) else { return }
        Task {
            do {
                let loaded = try await VersionPages.load(version, from: store)
                guard selection == id else { return }
                failed = false
                startPage = 0
                pages = loaded
            } catch {
                failed = true
                pages = VersionPages(versionID: id, document: PDFDocument(), firstPage: [:])
            }
        }
    }
}
