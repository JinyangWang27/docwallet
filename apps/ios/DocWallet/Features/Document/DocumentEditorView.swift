import DocWalletCore
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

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

struct DocumentEditorView: View {
    @Environment(WalletStore.self) private var store
    @Environment(PrivacySession.self) private var privacy
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Holder.createdAt) private var holders: [Holder]
    @Bindable var draft: DocumentDraft
    /// What the add flow already filled in from its scan, shown when the editor opens.
    var initialStatus: AutofillStatus?
    /// Suggestions the add flow couldn't apply by itself (different cards), shown for review when it opens.
    var initialSuggestions: SuggestionResult?
    /// The type was worked out from the scan, so say so beside it.
    var detectedType = false

    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showingScanner = false
    @State private var showingImporter = false
    @State private var recognizing = false
    @State private var importingPhotos = false
    @State private var suggestionResult: SuggestionResult?
    @State private var autofillStatus: AutofillStatus?
    @State private var recognition: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var confirmDiscard = false
    @State private var showingPhotos = false
    @State private var showingMore = false
    /// Template fields shown under Details: primary ones plus any holding a value. Worked out when the editor
    /// opens and after each scan, never while typing, so rows don't jump.
    @State private var upfrontIDs: Set<UUID> = []
    @State private var appeared = false
    @State private var showingTypes = false
    @State private var typeWasDetected = false
    @State private var reviewing: ImportReviewModel?

    private var isNew: Bool { draft.existingID == nil }
    private var moreCount: Int { draft.fields.filter { !$0.isCustom && !upfrontIDs.contains($0.id) }.count }

    private func refreshUpfront() {
        let primary = Set(draft.template.fields.filter(\.primary).map(\.key))
        upfrontIDs.formUnion(
            draft.fields.filter { !$0.isCustom && (primary.contains($0.key) || !$0.value.isEmpty) }.map(\.id))
    }
    private var hasNewAttachments: Bool { draft.attachments.contains { $0.newData != nil } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    typeRow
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
                }

                attachmentsSection

                Section("Details") {
                    ForEach($draft.fields) { $field in
                        if !field.isCustom && upfrontIDs.contains(field.id) {
                            FieldEditorRow(field: $field, lockable: !draft.isDateIndexField(field))
                        }
                    }
                    // Custom fields are always the user's own, so they stay in view.
                    ForEach($draft.fields) { $field in
                        if field.isCustom {
                            FieldEditorRow(field: $field, lockable: true) {
                                draft.fields.removeAll { $0.id == field.id }
                            }
                        }
                    }
                }

                Section {
                    DisclosureGroup(isExpanded: $showingMore) {
                        ForEach($draft.fields) { $field in
                            if !field.isCustom && !upfrontIDs.contains(field.id) {
                                FieldEditorRow(field: $field, lockable: !draft.isDateIndexField(field))
                            }
                        }
                        Button { draft.addCustomField() } label: { Label("Add Field", systemImage: "plus") }
                        if draft.template.expiryDateKey != nil {
                            ReminderDaysPicker(title: "Remind me", days: $draft.reminderDays, allowsOff: true) {
                                Text("\($0) days before expiry")
                            }
                        }
                    } label: {
                        Text(moreCount > 0 ? "More details (\(moreCount))" : "More options")
                    }
                    .accessibilityIdentifier("moreDetails")
                } footer: {
                    if showingMore {
                        Text("Card security codes (CVV/CVC) are never stored. Reminders are local notifications on this device.")
                    }
                }
            }
            .onAppear {
                refreshUpfront()
                guard !appeared else { return }
                appeared = true
                typeWasDetected = detectedType
                autofillStatus = initialStatus
                suggestionResult = initialSuggestions
            }
            // Collapsing "More details" must not hide what the user just typed there.
            .onChange(of: showingMore) { _, open in if !open { refreshUpfront() } }
            // A scan fills fields in one go: move them into view then.
            .onChange(of: draft.fields.map(\.scannedValue)) { refreshUpfront() }
            .photosPicker(isPresented: $showingPhotos, selection: $photoItems, maxSelectionCount: 6, matching: .images)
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
                        // Recognition fills the draft when it finishes; saving first would drop its results.
                        .disabled(!draft.canSave || importingPhotos || recognizing)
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
                    if !pages.isEmpty { autofill() }
                } onCancel: {
                    showingScanner = false
                }
                .ignoresSafeArea()
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) {
                importFiles($0)
            }
            .onChange(of: photoItems) { _, items in loadPhotos(items) }
            .sheet(item: $reviewing) { model in
                NavigationStack {
                    ImportReviewView(model: model) {
                        reviewing = nil
                    } onDone: { reviewed in
                        reviewing = nil
                        add(reviewed)
                    }
                }
                .interactiveDismissDisabled()
            }
            .sheet(isPresented: $showingTypes) {
                NavigationStack {
                    DocumentTypeList(current: draft.type) { changeType(to: $0) }
                        .navigationTitle("Document Type")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showingTypes = false } }
                        }
                }
            }
            .sheet(item: $suggestionResult) { result in
                SuggestionsView(result: result, type: draft.type) {
                    draft.applyScan($0, holders: holders)
                    autofillStatus = nil  // the user has now reviewed every suggestion
                }
            }
            .alert("Something Went Wrong", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    /// The type, and for a new document a way to change it (a wrong guess from the scan, or a wrong pick).
    private var typeRow: some View {
        HStack(spacing: 12) {
            DocumentIcon(type: draft.type, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.type.localizedName).font(.headline)
                if typeWasDetected {
                    Text("Recognised from the scan").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if isNew {
                Button("Change") { showingTypes = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel(Text("Change document type"))
                    .accessibilityIdentifier("changeType")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("documentType")
    }

    private func changeType(to type: DocumentType) {
        showingTypes = false
        guard type != draft.type else { return }
        draft.retype(to: type, defaultReminderDays: AppSettings.defaultReminderDays(for: type))
        typeWasDetected = false
        upfrontIDs = []
        refreshUpfront()
        // Read the scans again for the new type's fields (the text itself is kept, so this is quick).
        if hasNewAttachments { autofill() }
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

            Menu {
                if DocumentScannerView.isSupported {
                    Button { showingScanner = true } label: { Label("Scan with Camera", systemImage: "doc.viewfinder") }
                }
                Button { showingPhotos = true } label: { Label("Choose from Photos", systemImage: "photo.on.rectangle") }
                Button { showingImporter = true } label: { Label("Import from Files", systemImage: "folder") }
            } label: {
                HStack {
                    Label("Add Scan or File", systemImage: "plus.viewfinder")
                    if importingPhotos {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(importingPhotos)
            .accessibilityIdentifier("addScanOrFile")
            if let autofillStatus {
                autofillStatus.label
                    .font(.footnote)
                    .foregroundStyle(autofillStatus.isWarning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .accessibilityIdentifier("autofillStatus")
            }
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
                Text("Files are encrypted on this device.")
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
            let (sources, failed) = await ImportLoader.load(items)
            photoItems = []
            if failed { errorMessage = String(localized: "One of the photos couldn't be read.") }
            received(sources)
        }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        let (sources, failures) = ImportLoader.load(urls)
        if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
        received(sources)
    }

    /// Photos and files go through the review before they are attached and read.
    private func received(_ sources: [ImportSource]) {
        guard !sources.isEmpty else { return }
        reviewing = ImportReviewModel(sources: sources)
    }

    private func add(_ imports: [ReviewedImport]) {
        for item in imports {
            var attachment = item.attachment
            attachment.label = draft.nextAttachmentLabel(for: item.kind)
            draft.attachments.append(attachment)
        }
        if !imports.isEmpty { autofill() }
    }

    /// Review sheet: every suggestion, including ones that differ from what the user entered.
    private func recognize() {
        runRecognition { suggestionResult = $0 }
    }

    /// After new scans or files arrive: fill what is safe to fill (see `DocumentDraft.autofill`) without asking,
    /// and say what happened. Only problems open a sheet.
    private func autofill() {
        runRecognition { result in
            if result.differentCards {
                autofillStatus = nil
                suggestionResult = result
                return
            }
            let (filled, skipped) = draft.autofill(result.suggestions, holders: holders)
            autofillStatus = AutofillStatus(filled: filled, skipped: skipped, foundText: result.foundText)
        }
    }

    /// Recognizes all newly added attachments. A newer run replaces one still in progress, and a result is
    /// dropped if the attachments changed meanwhile (e.g. a wrong scan was deleted), so it never fills the
    /// draft from a file that is no longer attached.
    private func runRecognition(_ completion: @escaping (SuggestionResult) -> Void) {
        recognition?.cancel()
        recognizing = true
        let attachments = draft.attachments.filter { $0.newData != nil }
        let ids = Set(attachments.map(\.id))
        let type = draft.type
        let cached = draft.recognizedTexts
        recognition = Task {
            let today = ISODay.today
            let texts = await OCRService.texts(for: attachments, cached: cached, today: today)
            guard !Task.isCancelled else { return }
            draft.recognizedTexts.merge(texts) { _, new in new }
            let result = OCRService.suggestions(
                texts: attachments.map { texts[$0.id] ?? "" }, for: type, today: today)
            recognizing = false
            guard Set(draft.attachments.filter { $0.newData != nil }.map(\.id)) == ids else { return }
            completion(result)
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
                // An open lock on every empty row is noise: offer it once there is a value to protect.
                if lockable && (isProtected || !field.value.isEmpty) {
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
