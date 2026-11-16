import DocWalletCore
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Picks a document type, then opens the editor.
struct AddDocumentView: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Holder.createdAt) private var holders: [Holder]
    @AppStorage(AppSettings.reminderDaysKey) private var defaultReminderDays = 30
    let preferredHolderID: UUID?
    @State private var draft: DocumentDraft?

    var body: some View {
        if let draft {
            DocumentEditorView(draft: draft)
        } else {
            NavigationStack {
                List {
                    ForEach(DocumentCategory.all) { category in
                        let types = DocumentType.all.filter { $0.category == category }
                        Section(category.localizedName) {
                            ForEach(types) { type in
                                Button {
                                    let preferred = holders.first { $0.id == preferredHolderID }?.id
                                    draft = DocumentDraft(
                                        type: type, holderID: preferred ?? holders.first?.id,
                                        defaultReminderDays: defaultReminderDays)
                                } label: {
                                    HStack(spacing: 12) {
                                        DocumentIcon(type: type, size: 32)
                                        Text(type.localizedName).foregroundStyle(.primary)
                                    }
                                }
                                .accessibilityIdentifier("type.\(type.rawValue)")
                            }
                        }
                    }
                }
                .navigationTitle("Add Document")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                }
            }
        }
    }
}

struct SuggestionResult: Identifiable {
    let id = UUID()
    let suggestions: [FieldSuggestion]
    let foundText: Bool
    var differentCards = false
}

struct DocumentEditorView: View {
    @Environment(WalletStore.self) private var store
    @Environment(PrivacySession.self) private var privacy
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Holder.createdAt) private var holders: [Holder]
    @Bindable var draft: DocumentDraft

    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showingScanner = false
    @State private var showingImporter = false
    @State private var recognizing = false
    @State private var importingPhotos = false
    @State private var suggestionResult: SuggestionResult?
    @State private var errorMessage: String?
    @State private var confirmDiscard = false

    private var isNew: Bool { draft.existingID == nil }
    private var hasNewAttachments: Bool { draft.attachments.contains { $0.newData != nil } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $draft.title)
                        .accessibilityIdentifier("documentTitle")
                    Picker("Holder", selection: $draft.holderID) {
                        if let name = draft.newHolderName { Text("\(name) (New)").tag(UUID?.none) }
                        ForEach(holders) { Text($0.name).tag(Optional($0.id)) }
                    }
                    if let holder = holders.first(where: { $0.id == draft.holderID }),
                        let name = draft.nameToRemember(for: holder)
                    {
                        Toggle("Remember “\(name)” as another name for \(holder.name)", isOn: $draft.remembersScannedName)
                            .font(.subheadline)
                    }
                } header: {
                    Label(draft.type.localizedName, systemImage: draft.type.symbol)
                }

                attachmentsSection

                Section("Details") {
                    ForEach($draft.fields) { $field in
                        if !field.isCustom {
                            FieldEditorRow(field: $field, lockable: !draft.isDateIndexField(field))
                        }
                    }
                }

                Section {
                    ForEach($draft.fields) { $field in
                        if field.isCustom {
                            FieldEditorRow(field: $field, lockable: true) {
                                draft.fields.removeAll { $0.id == field.id }
                            }
                        }
                    }
                    Button { draft.addCustomField() } label: { Label("Add Field", systemImage: "plus") }
                } header: {
                    Text("Custom fields")
                } footer: {
                    Text("Card security codes (CVV/CVC) are never stored.")
                }

                if draft.template.expiryDateKey != nil {
                    Section {
                        Picker("Remind me", selection: $draft.reminderDays) {
                            Text("Off").tag(Int?.none)
                            ForEach(AppSettings.reminderChoices, id: \.self) { Text("\($0) days before expiry").tag(Int?.some($0)) }
                        }
                    } header: {
                        Text("Reminder")
                    } footer: {
                        Text("A local notification on this device. Nothing is sent to a server.")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(isNew ? "New Document" : "Edit Document")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { confirmDiscard = true }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!draft.canSave || importingPhotos)
                        .accessibilityIdentifier("saveDocument")
                }
            }
            .confirmationDialog("Discard changes?", isPresented: $confirmDiscard) {
                Button("Discard Changes", role: .destructive) { dismiss() }
            }
            .fullScreenCover(isPresented: $showingScanner) {
                DocumentScannerView { pages in
                    pages.forEach { addAttachment($0, kind: .image, pageCount: 1) }
                    showingScanner = false
                } onCancel: {
                    showingScanner = false
                }
                .ignoresSafeArea()
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) {
                importFiles($0)
            }
            .onChange(of: photoItems) { _, items in loadPhotos(items) }
            .sheet(item: $suggestionResult) { result in
                SuggestionsView(result: result, type: draft.type) {
                    draft.applyScan($0, holders: holders)
                }
            }
            .alert("Something Went Wrong", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var attachmentsSection: some View {
        Section {
            ForEach($draft.attachments) { $attachment in
                HStack {
                    Image(systemName: attachment.kind == .pdf ? "doc.richtext" : "photo").foregroundStyle(.secondary)
                    TextField("Label", text: $attachment.label)
                    if attachment.kind == .pdf {
                        Text("\(attachment.pageCount) pages").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { draft.attachments.remove(atOffsets: $0) }
            .onMove { draft.attachments.move(fromOffsets: $0, toOffset: $1) }

            if DocumentScannerView.isSupported {
                Button { showingScanner = true } label: { Label("Scan with Camera", systemImage: "doc.viewfinder") }
            }
            PhotosPicker(selection: $photoItems, maxSelectionCount: 6, matching: .images) {
                HStack {
                    Label("Choose from Photos", systemImage: "photo.on.rectangle")
                    if importingPhotos {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(importingPhotos)
            Button { showingImporter = true } label: { Label("Import from Files", systemImage: "folder") }
            if hasNewAttachments {
                Button(action: recognize) {
                    HStack {
                        Label("Suggest Details from Scan", systemImage: "text.viewfinder")
                        if recognizing {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(recognizing)
            }
        } header: {
            Text("Scans & files")
        } footer: {
            if !DocumentScannerView.isSupported {
                Text("Camera scanning isn't available on this device. You can import images or PDFs, or type the details.")
            } else {
                Text("Add the front and back, or a multi-page PDF. Files are encrypted on this device.")
            }
        }
    }

    private func addAttachment(_ data: Data, kind: AttachmentKind, pageCount: Int) {
        draft.attachments.append(
            DraftAttachment(kind: kind, label: draft.nextAttachmentLabel(for: kind), pageCount: pageCount, newData: data))
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        // Save stays disabled until every picked photo is in the draft.
        importingPhotos = true
        Task {
            defer { importingPhotos = false }
            for item in items {
                guard let data = try? await item.loadTransferable(type: Data.self),
                    let jpeg = ImageProcessing.normalizedJPEG(data)
                else {
                    errorMessage = String(localized: "One of the photos couldn't be read.")
                    continue
                }
                addAttachment(jpeg, kind: .image, pageCount: 1)
            }
            photoItems = []
        }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else {
                errorMessage = String(localized: "\(url.lastPathComponent) couldn't be read.")
                continue
            }
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
                guard let pages = ImageProcessing.pdfPageCount(data) else {
                    errorMessage = String(localized: "\(url.lastPathComponent) isn't a readable PDF.")
                    continue
                }
                addAttachment(data, kind: .pdf, pageCount: pages)
            } else if let jpeg = ImageProcessing.normalizedJPEG(data) {
                addAttachment(jpeg, kind: .image, pageCount: 1)
            } else {
                errorMessage = String(localized: "\(url.lastPathComponent) isn't a supported image.")
            }
        }
    }

    private func recognize() {
        recognizing = true
        let attachments = draft.attachments.filter { $0.newData != nil }
        Task {
            let texts = await OCRService.recognizeText(in: attachments)
            let text = texts.joined(separator: "\n")
            let differentCards = OCRService.containsDifferentCards(texts, today: ISODay.today)
            let suggestions = differentCards ? [] : suggestFields(documentType: draft.type, ocrText: text, today: ISODay.today)
            recognizing = false
            suggestionResult = SuggestionResult(suggestions: suggestions, foundText: !text.isEmpty, differentCards: differentCards)
        }
    }

    private func save() {
        do {
            try store.save(draft)
            dismiss()
        } catch StoreError.forbiddenField {
            errorMessage = String(localized: "Card security codes (CVV/CVC) can't be stored.")
        } catch {
            errorMessage = String(localized: "The document couldn't be saved. Nothing was changed.")
        }
    }
}

struct FieldEditorRow: View {
    @Binding var field: DraftField
    let lockable: Bool
    var onDelete: (() -> Void)?

    private var isProtected: Bool { field.isProtected || field.sensitivity.protectionRequired }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if field.isCustom {
                    TextField("Field name", text: $field.label)
                        .font(.caption.weight(.medium))
                } else {
                    Text(field.displayLabel).font(.caption).foregroundStyle(.secondary)
                }
                if field.fromScan {
                    Text("From scan · check it").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                }
                Spacer()
                if lockable {
                    Button {
                        field.isProtected.toggle()
                    } label: {
                        Image(systemName: isProtected ? "lock.fill" : "lock.open")
                            .foregroundStyle(isProtected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    }
                    .disabled(field.sensitivity.protectionRequired)
                    .accessibilityLabel(isProtected ? Text("Protected") : Text("Not protected"))
                }
                if let onDelete {
                    Button(role: .destructive, action: onDelete) { Image(systemName: "minus.circle.fill") }
                        .accessibilityLabel(Text("Remove field"))
                }
            }
            .buttonStyle(.borderless)
            input
            if field.hasForbiddenLabel {
                Text("Card security codes can't be stored.").font(.caption).foregroundStyle(.red)
            } else if !field.value.isEmpty, let issue = field.issue {
                Label(issue.message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var input: some View {
        switch field.kind {
        case .date:
            DateFieldInput(value: $field.value)
        case .sex:
            Picker(field.displayLabel, selection: $field.value) {
                Text("—").tag("")
                Text(verbatim: "M").tag("M")
                Text(verbatim: "F").tag("F")
                Text(verbatim: "X").tag("X")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        default:
            TextField(field.displayLabel, text: $field.value, axis: field.kind.isMultiline ? .vertical : .horizontal)
                .font(field.kind == .mrz ? .body.monospaced() : .body)
                .keyboardType(keyboard)
                .textInputAutocapitalization(capitalization)
                .autocorrectionDisabled()
                .textContentType(nil)
                .privacySensitive(isProtected)
                .lineLimit(field.kind.isMultiline ? 2...5 : 1...1)
                .accessibilityIdentifier("field.\(field.key)")
        }
    }

    private var keyboard: UIKeyboardType {
        switch field.kind {
        case .cardNumber: .numberPad
        case .phone: .phonePad
        case .monthYear: .numbersAndPunctuation
        default: .default
        }
    }

    private var capitalization: TextInputAutocapitalization {
        switch field.kind {
        case .documentNumber, .iban, .bic, .country, .mrz: .characters
        case .name, .address, .text: .words
        default: .never
        }
    }
}

/// Optional civil date: empty until set, then a compact picker. The picker only replaces the text field once
/// the value is a complete, real `YYYY-MM-DD` day, so typing is never interrupted; other typed forms
/// (`DD.MM.YYYY`, `2030-1-5`) are normalized by the core when typing ends.
struct DateFieldInput: View {
    @Binding var value: String
    @FocusState private var focused: Bool

    var body: some View {
        if let date = ISODay.date(from: value) {
            HStack {
                DatePicker(
                    "Date", selection: Binding(get: { date }, set: { value = ISODay.string(from: $0) }),
                    displayedComponents: .date
                )
                .labelsHidden()
                Spacer()
                Button { value = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Clear date"))
            }
        } else {
            HStack {
                TextField("YYYY-MM-DD", text: $value)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit(normalize)
                    .onChange(of: focused) { _, isFocused in if !isFocused { normalize() } }
                Button("Pick Date") { value = ISODay.today }
                    .buttonStyle(.borderless)
            }
        }
    }

    private func normalize() {
        let normalized = normalizeField(kind: .date, value: value)
        if normalized != value { value = normalized }
    }
}

/// Lets the user confirm OCR suggestions. Values not confirmed by a checksum are clearly flagged.
struct SuggestionsView: View {
    @Environment(\.dismiss) private var dismiss
    let result: SuggestionResult
    let type: DocumentType
    let onApply: ([FieldSuggestion]) -> Void
    @State private var selected: Set<String>

    init(result: SuggestionResult, type: DocumentType, onApply: @escaping ([FieldSuggestion]) -> Void) {
        self.result = result
        self.type = type
        self.onApply = onApply
        _selected = State(initialValue: Set(result.suggestions.map(\.key)))
    }

    private func label(_ key: String) -> String {
        type.template.fields.first { $0.key == key }?.localizedLabel ?? key
    }

    var body: some View {
        NavigationStack {
            List {
                if result.differentCards {
                    ContentUnavailableView {
                        Label("Different Cards Found", systemImage: "rectangle.on.rectangle.slash")
                    } description: {
                        Text("These attachments contain more than one card. Remove the ones that don't belong to this document, then try again.")
                    }
                } else if result.suggestions.isEmpty {
                    ContentUnavailableView {
                        Label("No Details Recognised", systemImage: "text.viewfinder")
                    } description: {
                        Text(result.foundText
                             ? "Text was found, but nothing matched this document type. Enter the details manually."
                             : "No text was found. Try a sharper, well-lit scan, or enter the details manually.")
                    }
                } else {
                    Section {
                        ForEach(result.suggestions, id: \.key) { s in
                            Toggle(isOn: Binding(
                                get: { selected.contains(s.key) },
                                set: { if $0 { selected.insert(s.key) } else { selected.remove(s.key) } })
                            ) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(label(s.key)).font(.caption).foregroundStyle(.secondary)
                                    Text(s.value).font(.body.monospaced()).lineLimit(3)
                                    if s.verified {
                                        Label("Check digits match", systemImage: "checkmark.seal.fill")
                                            .font(.caption).foregroundStyle(.green)
                                    } else {
                                        Label("Not verified — compare with your document", systemImage: "exclamationmark.triangle.fill")
                                            .font(.caption).foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    } footer: {
                        Text("Scans can be misread. Compare each value with your document. You can still edit everything before saving.")
                    }
                }
            }
            .navigationTitle("Suggested Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if !result.suggestions.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Use Selected") {
                            onApply(result.suggestions.filter { selected.contains($0.key) })
                            dismiss()
                        }
                        .disabled(selected.isEmpty)
                    }
                }
            }
        }
    }
}
