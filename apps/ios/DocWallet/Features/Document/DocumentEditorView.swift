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
    /// A type change waiting for the user to accept losing the values the new type has no field for.
    @State private var pendingType: DocumentType?
    @State private var typeWasDetected = false
    @State private var reviewing: ImportReviewModel?
    @State private var showingProtection = false
    /// The version that scans, photos or files being added go to (the first one when `nil`).
    @State private var addingTo: UUID?
    /// What the draft held when the editor opened, so Cancel only asks when something changed.
    @State private var initialSignature: [String]?

    private var isNew: Bool { draft.existingID == nil }
    private var moreCount: Int { draft.fields.filter { !$0.isCustom && !upfrontIDs.contains($0.id) }.count }

    private func refreshUpfront() {
        let primary = Set(draft.template.fields.filter(\.primary).map(\.key))
        upfrontIDs.formUnion(
            draft.fields.filter { !$0.isCustom && (primary.contains($0.key) || !$0.value.isEmpty) }.map(\.id))
    }
    /// New pages that are read for suggestions: not those added to a translation or an attestation.
    private var hasNewAttachments: Bool { !draft.readableNewAttachments.isEmpty }

    /// Whether Cancel would lose anything: an edit since the editor opened, or for a new document anything
    /// at all (a scan, its details) beyond the empty template.
    private var hasChanges: Bool {
        if let initialSignature, draft.contentSignature != initialSignature { return true }
        return isNew && (!draft.attachments.isEmpty || draft.fields.contains { !$0.value.isEmpty })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    typeRow
                    TextField("Title", text: $draft.title)
                        .accessibilityIdentifier("documentTitle")
                    Picker("Holder", selection: Binding(get: { draft.holderID }, set: { draft.chooseHolder($0) })) {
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

                if draft.versions.count > 1 {
                    ForEach(draft.versions) { version in versionPagesSection(version) }
                    scanStatusSection
                } else {
                    attachmentsSection
                }

                Section {
                    ForEach($draft.fields) { $field in
                        if !field.isCustom && upfrontIDs.contains(field.id) { row($field) }
                    }
                    // Custom fields are always the user's own, so they stay in view.
                    ForEach($draft.fields) { $field in
                        if field.isCustom {
                            row($field) { draft.fields.removeAll { $0.id == field.id } }
                        }
                    }
                    Button { draft.addCustomField() } label: { Label("Add Field", systemImage: "plus") }
                        .accessibilityIdentifier("addField")
                } header: {
                    Text("Details")
                } footer: {
                    Text("Card security codes (CVV/CVC) are never stored.")
                }

                if draft.template.expiryDateKey != nil {
                    Section {
                        ReminderDaysPicker(title: "Remind me", days: $draft.reminderDays, allowsOff: true) {
                            Text("\($0) days before expiry")
                        }
                    } footer: {
                        Text("A notification on this device before the document expires.")
                    }
                }

                Section {
                    if moreCount > 0 {
                        DisclosureGroup(isExpanded: $showingMore) {
                            ForEach($draft.fields) { $field in
                                if !field.isCustom && !upfrontIDs.contains(field.id) { row($field) }
                            }
                        } label: {
                            Text("More details (\(moreCount))")
                        }
                        .accessibilityIdentifier("moreDetails")
                    }
                    Button { showingProtection = true } label: {
                        Label("Protected Details…", systemImage: "lock")
                    }
                    .accessibilityIdentifier("protectionSettings")
                } footer: {
                    Text("Sensitive details such as document numbers are protected automatically: encrypted, and hidden until DocWallet is unlocked.")
                }
            }
            .sheet(isPresented: $showingProtection) {
                ProtectionSettingsView(draft: draft)
            }
            .onAppear {
                refreshUpfront()
                guard !appeared else { return }
                appeared = true
                initialSignature = draft.contentSignature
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
            .interactiveDismissDisabled(hasChanges)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { if hasChanges { confirmDiscard = true } else { dismiss() } }
                        .accessibilityIdentifier("cancelEditing")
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
                    add(pages.map { DraftAttachment(kind: .image, label: "", pageCount: 1, newData: $0) })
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
            .confirmationDialog(
                pendingType.map { Text("Change to \($0.localizedName)?") } ?? Text(verbatim: ""),
                isPresented: Binding(get: { pendingType != nil }, set: { if !$0 { pendingType = nil } }),
                titleVisibility: .visible, presenting: pendingType
            ) { type in
                Button("Change Type", role: .destructive) { retype(to: type) }
                    .accessibilityIdentifier("confirmChangeType")
            } message: { type in
                Text("These details will be removed: \(draft.valuesLost(byRetypingTo: type).joined(separator: ", "))")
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

    private func row(_ field: Binding<DraftField>, onDelete: (() -> Void)? = nil) -> some View {
        FieldEditorRow(field: field, documentType: draft.type, onDelete: onDelete)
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
        if draft.valuesLost(byRetypingTo: type).isEmpty {
            retype(to: type)
        } else {
            pendingType = type
        }
    }

    private func retype(to type: DocumentType) {
        pendingType = nil
        draft.retype(to: type, defaultReminderDays: AppSettings.defaultReminderDays(for: type))
        typeWasDetected = false
        upfrontIDs = []
        refreshUpfront()
        // Read the scans again for the new type's fields (the text itself is kept, so this is quick).
        if hasNewAttachments { autofill() }
    }

    /// One document version (the usual case): its pages, as before versions existed.
    private var attachmentsSection: some View {
        Section {
            pageRows(of: draft.versions[0].id)
            addMenu(to: draft.versions[0].id, title: "Add Scan or File", identifier: "addScanOrFile")
            scanStatus
        } header: {
            Text("Scans & files")
        } footer: {
            sourcesFooter
        }
    }

    /// The pages of one of several versions, under its name. Pages stay in their version: they can be
    /// relabelled, reordered and removed, and more can be added to it.
    private func versionPagesSection(_ version: DraftVersion) -> some View {
        Section {
            pageRows(of: version.id)
            addMenu(to: version.id, title: "Add Pages", identifier: "addPages.\(draft.versions.firstIndex(of: version) ?? 0)")
        } header: {
            Text(version.title)
        } footer: {
            if !version.kind.readsForSuggestions {
                Text("Pages of a translation or attestation aren't read: the details stay as they are.")
            }
        }
    }

    /// With several versions, the scan status and suggestions below all of them.
    @ViewBuilder private var scanStatusSection: some View {
        if autofillStatus != nil || hasNewAttachments {
            Section { scanStatus } footer: { sourcesFooter }
        }
    }

    private func pageRows(of versionID: UUID) -> some View {
        // By id, not index: a row being deleted must not read past the end of the list.
        ForEach(draft.pageIndices(of: versionID).map { draft.attachments[$0] }) { page in
            HStack {
                Image(systemName: page.kind == .pdf ? "doc.richtext" : "photo").foregroundStyle(.secondary)
                TextField("Label", text: Binding(
                    get: { draft.attachments.first { $0.id == page.id }?.label ?? "" },
                    set: { label in
                        if let i = draft.attachments.firstIndex(where: { $0.id == page.id }) { draft.attachments[i].label = label }
                    }))
                if page.kind == .pdf {
                    Text("\(page.pageCount) pages").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onDelete { draft.removePages(of: versionID, atOffsets: $0) }
        .onMove { draft.movePages(of: versionID, fromOffsets: $0, toOffset: $1) }
    }

    private func addMenu(to versionID: UUID, title: LocalizedStringKey, identifier: String) -> some View {
        Menu {
            if DocumentScannerView.isSupported {
                Button { addingTo = versionID; showingScanner = true } label: { Label("Scan with Camera", systemImage: "doc.viewfinder") }
            }
            Button { addingTo = versionID; showingPhotos = true } label: { Label("Choose from Photos", systemImage: "photo.on.rectangle") }
            Button { addingTo = versionID; showingImporter = true } label: { Label("Import from Files", systemImage: "folder") }
        } label: {
            HStack {
                Label(title, systemImage: "plus.viewfinder")
                if importingPhotos && addingTo == versionID {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .disabled(importingPhotos)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private var sourcesFooter: some View {
        if !DocumentScannerView.isSupported {
            Text("Camera scanning isn't available on this device. You can import images or PDFs, or type the details.")
        } else {
            Text("Files are encrypted on this device.")
        }
    }

    @ViewBuilder private var scanStatus: some View {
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
        add(imports.map(\.attachment))
    }

    /// Adds pages to the version chosen in its menu. They are read for suggestions only when that version's kind
    /// carries the document's own text (see `VersionKind.readsForSuggestions`).
    private func add(_ pages: [DraftAttachment]) {
        guard !pages.isEmpty else { return }
        let versionID = addingTo.flatMap { id in draft.versions.first { $0.id == id }?.id } ?? draft.versions[0].id
        let reads = draft.versions.first { $0.id == versionID }?.kind.readsForSuggestions == true
        // Pages that are never read don't keep their full-size page images in memory.
        draft.addPages(reads ? pages : pages.map { var page = $0; page.ocrImages = []; return page }, to: versionID)
        if reads { autofill() }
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
        let attachments = draft.readableNewAttachments
        let ids = Set(attachments.map(\.id))
        let type = draft.type
        let cached = draft.recognizedTexts
        recognition = Task {
            let today = ISODay.today
            let texts = await OCRService.texts(for: attachments, cached: cached, today: today)
            guard !Task.isCancelled else { return }
            draft.remember(texts)
            let result = OCRService.suggestions(
                texts: attachments.map { texts[$0.id] ?? "" }, for: type, today: today)
            recognizing = false
            guard Set(draft.readableNewAttachments.map(\.id)) == ids else { return }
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
    let documentType: DocumentType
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
                // Protection is set from the field's sensitivity; changing it is under "Protected Details…".
                if isProtected {
                    Image(systemName: "lock.fill")
                        .imageScale(.small)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Protected"))
                }
                if field.fromScan {
                    Text("From scan · check it").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                }
                Spacer()
                if let onDelete {
                    Button(role: .destructive, action: onDelete) { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text("Remove field"))
                }
            }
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
            DateFieldInput(
                value: $field.value, label: field.displayLabel,
                hint: dateFieldHint(documentType: documentType, key: field.key, today: ISODay.today),
                identifier: "field.\(field.key)")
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

/// An optional civil date, shown as a button with the date (or "Add Date"). It opens a picker on a sensible
/// day for the field (from the core: a birth date years back, an expiry years ahead), limited to the days the
/// field allows. The date can also be typed in any form the core reads (`DD.MM.YYYY`, `2030-1-5`…).
struct DateFieldInput: View {
    @Binding var value: String
    let label: String
    let hint: DateFieldHint
    var identifier = ""
    @State private var editing = false

    var body: some View {
        HStack {
            Button {
                editing = true
            } label: {
                if value.isEmpty {
                    Label("Add Date", systemImage: "calendar.badge.plus")
                } else {
                    Text(ISODay.date(from: value).map { $0.formatted(date: .long, time: .omitted) } ?? value)
                        .foregroundStyle(.primary)
                }
            }
            .buttonStyle(.borderless)
            // A set date reads as a value; only "Add Date" looks like an action.
            .tint(value.isEmpty ? Color.accentColor : Color.primary)
            .accessibilityLabel(Text(label))
            .accessibilityValue(value.isEmpty ? Text("Not set") : Text(ISODay.display(value)))
            .accessibilityIdentifier(identifier)
            Spacer()
            if !value.isEmpty {
                Button { value = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Clear date"))
            }
        }
        .sheet(isPresented: $editing) {
            DatePickerSheet(value: $value, label: label, hint: hint)
                .presentationDetents([.medium, .large])
        }
    }
}

private struct DatePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var value: String
    let label: String
    let hint: DateFieldHint
    @State private var picked = Date.now
    @State private var typed = ""
    @FocusState private var typing: Bool

    /// The allowed days, unless the stored value lies outside them (a scan, an old entry): it must still show.
    /// The wheel is then open, and Done only accepts an allowed day or the stored value itself.
    private var range: ClosedRange<Date> {
        let earliest = hint.earliest.flatMap(ISODay.date(from:)) ?? .distantPast
        let latest = hint.latest.flatMap(ISODay.date(from:)) ?? .distantFuture
        guard hint.outOfRange(value, keeping: "") == nil else { return .distantPast ... .distantFuture }
        return earliest ... latest
    }

    private var pickedDay: String { ISODay.string(from: picked) }

    private var typedDate: String? {
        let normalized = normalizeField(kind: .date, value: typed)
        return ISODay.date(from: normalized) == nil ? nil : normalized
    }

    /// Why a typed day is outside the days the wheel allows, or `nil`. Typing the current value again is fine
    /// even when it lies outside them (a scan, an old entry).
    private var typedRangeIssue: Text? {
        typedDate.flatMap { rangeIssue(hint.outOfRange($0, keeping: value)) }
    }

    /// The same for the day on the wheel, which is open while the stored value lies outside the allowed days.
    private var pickedRangeIssue: Text? { rangeIssue(hint.outOfRange(pickedDay, keeping: value)) }

    private func rangeIssue(_ bound: DateFieldHint.Bound?) -> Text? {
        switch bound {
        case .after(let latest): Text("Can't be after \(ISODay.display(latest))")
        case .before(let earliest): Text("Can't be before \(ISODay.display(earliest))")
        case nil: nil
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker(label, selection: $picked, in: range, displayedComponents: .date)
                        .datePickerStyle(.wheel)
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("datePicker")
                }
                Section {
                    TextField("Or type it, e.g. 31.12.2030", text: $typed)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .focused($typing)
                        .onSubmit(useTyped)
                        .accessibilityIdentifier("typedDate")
                } footer: {
                    if !typed.isEmpty && typedDate == nil {
                        Text("Not a valid date").foregroundStyle(.orange)
                    } else if let typedRangeIssue {
                        typedRangeIssue.foregroundStyle(.orange)
                    } else if typed.isEmpty, let pickedRangeIssue {
                        pickedRangeIssue.foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle(label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if !typed.isEmpty { useTyped() } else {
                            guard pickedRangeIssue == nil else { return }
                            value = pickedDay
                            dismiss()
                        }
                    }
                    .disabled(
                        typed.isEmpty ? pickedRangeIssue != nil : (typedDate == nil || typedRangeIssue != nil))
                    .accessibilityIdentifier("dateDone")
                }
            }
            .onAppear {
                picked = ISODay.date(from: value) ?? ISODay.date(from: hint.initial) ?? .now
            }
        }
    }

    private func useTyped() {
        guard let typedDate, typedRangeIssue == nil else { return }
        value = typedDate
        dismiss()
    }
}

extension DateFieldHint {
    enum Bound: Equatable {
        case after(String)
        case before(String)
    }

    /// The bound `day` (`YYYY-MM-DD`) breaks, or `nil` when it is allowed. `kept`, the field's current value, is
    /// always allowed, so a date from a scan or an old entry can be kept as it is but not swapped for another
    /// out-of-range one.
    func outOfRange(_ day: String, keeping kept: String) -> Bound? {
        guard day != kept, let date = ISODay.date(from: day) else { return nil }
        if let latest, let last = ISODay.date(from: latest), date > last { return .after(latest) }
        if let earliest, let first = ISODay.date(from: earliest), date < first { return .before(earliest) }
        return nil
    }
}

/// Where protection can be changed: each detail's lock, defaulted from its sensitivity. Highly sensitive
/// details are always protected; issue and expiry dates never are (they drive the index and reminders).
struct ProtectionSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var draft: DocumentDraft

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($draft.fields) { $field in
                        if !draft.isDateIndexField(field) && (!field.value.isEmpty || field.isCustom || field.isProtected) {
                            Toggle(isOn: Binding(
                                get: { field.isProtected || field.sensitivity.protectionRequired },
                                set: { field.isProtected = $0 })
                            ) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(field.displayLabel.isEmpty ? String(localized: "Custom field") : field.displayLabel)
                                    if field.sensitivity.protectionRequired {
                                        Text("Always protected").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(field.sensitivity.protectionRequired)
                        }
                    }
                } footer: {
                    Text("Protected details are encrypted on this device and hidden until DocWallet is unlocked. The defaults suit most people.")
                }
            }
            .navigationTitle("Protected Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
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
