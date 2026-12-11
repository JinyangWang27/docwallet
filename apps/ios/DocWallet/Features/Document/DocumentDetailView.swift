import DocWalletCore
import PDFKit
import SwiftUI

struct DocumentDetailView: View {
    @Environment(WalletStore.self) private var store
    @Environment(PrivacySession.self) private var privacy
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppSettings.clipboardSecondsKey) private var clipboardSeconds = Int(SecureClipboard.defaultExpiry)
    let document: WalletDocument

    @State private var handler = ProtectedActionHandler()
    @State private var editingDraft: DocumentDraft?
    @State private var viewing: AttachmentPreview?
    @State private var sharing: ExportedFile?
    @State private var exporting = false
    @State private var confirmDelete = false
    @State private var toast: String?
    @State private var deleteError = false
    @State private var presenting: VersionPresentation?
    /// Fields whose values this screen may have shown, captured while the document is alive: after a delete,
    /// `onDisappear` must not read the deleted document's fields.
    @State private var shownFieldIDs: Set<UUID> = []
    /// Attachments whose file failed to decrypt when opened; like a missing file, they can be removed.
    @State private var damaged: Set<UUID> = []
    /// The version whose pages are shown (the first when `nil` or gone).
    @State private var selectedVersionID: UUID?
    @State private var addingVersion = false
    @State private var managingVersions = false
    @AppStorage(AppSettings.protectionTipDismissedKey) private var tipDismissed = false

    private var template: DocumentTemplate { document.type.template }

    /// Issue/expiry are shown in the Validity section.
    private var detailFields: [DocumentField] {
        document.sortedFields.filter {
            $0.isCustom || ($0.key != template.issueDateKey && $0.key != template.expiryDateKey)
        }
    }

    var body: some View {
        List {
            header
            if template.issueDateKey != nil || template.expiryDateKey != nil { validity }
            if !tipDismissed && document.fields.contains(where: \.isProtected) { protectionTip }
            Section {
                if detailFields.isEmpty {
                    Text("No details yet. Tap Edit to add them.").foregroundStyle(.secondary)
                }
                ForEach(detailFields) { field in
                    FieldRow(
                        field: field,
                        revealed: privacy.hidesValues ? nil : privacy.revealed[field.id],
                        onCopy: { copy(field) })
                }
            } header: {
                Text("Details")
            } footer: {
                if !detailFields.isEmpty { Text("Tap a detail to copy it.") }
            }
            attachmentsSection
        }
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if document.fields.contains(where: \.isProtected) {
                ToolbarItem(placement: .primaryAction) {
                    Button { privacy.hidesValues.toggle() } label: {
                        Image(systemName: privacy.hidesValues ? "eye.slash" : "eye")
                    }
                    .accessibilityLabel(privacy.hidesValues ? Text("Show Protected Details") : Text("Hide Protected Details"))
                    .accessibilityIdentifier("toggleProtected")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { edit() }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button { addingVersion = true } label: { Label("Add Version…", systemImage: "plus.square.on.square") }
                    .accessibilityIdentifier("addVersion")
            }
            // Also with one version: its kind, language and label can be described without adding another.
            ToolbarItem(placement: .secondaryAction) {
                Button { managingVersions = true } label: { Label("Manage Versions…", systemImage: "square.stack") }
                    .accessibilityIdentifier("manageVersions")
            }
            ToolbarItem(placement: .secondaryAction) {
                Button { exportPDF() } label: { Label("Export as PDF", systemImage: "square.and.arrow.up") }
                    .disabled(exporting)
                    .accessibilityIdentifier("exportPDF")
            }
            ToolbarItem(placement: .secondaryAction) {
                Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Document", systemImage: "trash") }
            }
        }
        .confirmationDialog("Delete \(document.title)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Document", role: .destructive) { delete() }
        } message: {
            Text("The document, its details and its attachments will be removed from this device.")
        }
        .alert("Couldn't Delete", isPresented: $deleteError) { Button("OK", role: .cancel) {} }
        .sheet(item: $editingDraft) { draft in DocumentEditorView(draft: draft) }
        .sheet(item: $viewing) { AttachmentViewer(preview: $0) }
        .fullScreenCover(item: $presenting) { VersionPresenter(document: document, presentation: $0) }
        .sheet(isPresented: $addingVersion) {
            AddVersionView(document: document) { selectedVersionID = $0.id }
        }
        .sheet(isPresented: $managingVersions) { ManageVersionsView(document: document) }
        .sheet(item: $sharing) { ShareSheet(file: $0) }
        .overlay(alignment: .bottom) {
            if let toast { Toast(text: toast) }
        }
        .animation(.default, value: toast)
        .protectedActionAlerts(handler)
        .onChange(of: privacy.lockGeneration) {
            viewing = nil
            presenting = nil
            sharing = nil
        }
        // Shown values are decrypted again when the app is active again, after an edit, and when the eye is
        // reopened; hidden ones aren't kept in memory, and nothing is decrypted while in the background.
        .task(id: RevealKey(
            hidden: privacy.hidesValues, generation: privacy.lockGeneration, updated: document.updatedAt,
            active: scenePhase == .active, unlocked: privacy.isUnlocked)
        ) {
            showProtectedValues()
        }
        .onDisappear { shownFieldIDs.forEach { privacy.hide($0) } }
    }

    private var header: some View {
        Section {
            DocumentCard(document: document, style: .header)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .accessibilityAddTraits(.isHeader)
        }
    }

    /// Shown once, until dismissed: what the lock means and what copying does.
    private var protectionTip: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("Protected details", systemImage: "lock.shield.fill")
                    .font(.headline)
                    .foregroundStyle(.tint)
                Text("Details with a lock are encrypted on this device; the eye hides them. Copied values stay on this device and clear from the clipboard after \(clipboardSeconds) seconds, but apps you paste into keep what they receive.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Got It") { withAnimation { tipDismissed = true } }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("dismissProtectionTip")
            }
            .padding(.vertical, 4)
        }
    }

    private var validity: some View {
        Section("Validity") {
            // The field's own label, as in the PDF export: a degree's "Date awarded", a visa's "Valid from".
            if let key = template.issueDateKey {
                LabeledContent(
                    template.fields.first { $0.key == key }?.localizedLabel ?? String(localized: "Issued"),
                    value: document.issueDate.map(ISODay.display) ?? "—")
            }
            if let key = template.expiryDateKey {
                LabeledContent(template.fields.first { $0.key == key }?.localizedLabel ?? String(localized: "Expires")) {
                    HStack {
                        Text(document.expiryDate.map(ISODay.display) ?? "—")
                        ExpiryBadge(status: document.expiryStatus, showsNoExpiry: true)
                    }
                }
                LabeledContent("Reminder") {
                    if let days = document.reminderDays, document.expiryDate != nil {
                        Text("\(days) days before")
                    } else {
                        Text("Off")
                    }
                }
            }
        }
    }

    private var selectedVersion: DocumentVersion? {
        let versions = document.sortedVersions
        return versions.first { $0.id == selectedVersionID } ?? versions.first
    }

    /// With one version, its pages as they always were. With several, chips choose the version whose pages show.
    private var attachmentsSection: some View {
        Section("Attachments") {
            let versions = document.sortedVersions
            if versions.count > 1, let selected = selectedVersion {
                VStack(alignment: .leading, spacing: 6) {
                    VersionChips(
                        versions: versions,
                        selection: Binding(get: { selected.id }, set: { selectedVersionID = $0 }))
                    if !selected.label.isEmpty {
                        Text(selected.label).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Button { show(selected) } label: {
                    Label("Show Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .disabled(selected.attachments.isEmpty)
                .accessibilityIdentifier("showVersion")
            }
            let shown = selectedVersion?.sortedAttachments ?? []
            if shown.isEmpty {
                Text("No scans or files").foregroundStyle(.secondary)
            }
            ForEach(shown) { attachment in
                let available = store.attachmentFileExists(attachment)
                let isDamaged = damaged.contains(attachment.id)
                Button {
                    open(attachment)
                } label: {
                    HStack {
                        Label {
                            VStack(alignment: .leading) {
                                Text(attachment.label.isEmpty ? String(localized: "Attachment") : attachment.label)
                                    .foregroundStyle(.primary)
                                if !available {
                                    Text("File missing").font(.caption).foregroundStyle(.red)
                                } else if isDamaged {
                                    Text("File damaged").font(.caption).foregroundStyle(.red)
                                } else if attachment.kind == .pdf {
                                    Text("PDF · \(attachment.pageCount) pages").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: attachment.kind == .pdf ? "doc.richtext" : "photo")
                        }
                        Spacer()
                        Image(systemName: "lock.fill").font(.caption).foregroundStyle(.tertiary)
                    }
                }
                .swipeActions {
                    if !available || isDamaged {
                        Button("Remove", role: .destructive) { try? store.deleteAttachment(attachment) }
                    }
                }
                .contextMenu {
                    if available {
                        Button { open(attachment, fullScreen: true) } label: {
                            Label("Show Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                    }
                }
                .accessibilityAction(named: Text("Show Full Screen")) { open(attachment, fullScreen: true) }
                .accessibilityHint(versions.count > 1 ? Text(selectedVersion?.accessibilityTitle ?? "") : Text(verbatim: ""))
                .accessibilityIdentifier("attachment.\(attachment.sortIndex)")
            }
        }
    }

    private struct RevealKey: Equatable {
        let hidden: Bool
        let generation: Int
        let updated: Date
        let active: Bool
        let unlocked: Bool
    }

    /// Decrypts protected values for display while the app is active, unlocked and the eye is open. Never
    /// prompts (when locked, the lock screen shows instead). A damaged value just stays masked.
    private func showProtectedValues() {
        let protected = document.fields.filter(\.isProtected)
        shownFieldIDs.formUnion(protected.map(\.id))
        guard privacy.isUnlocked, !privacy.hidesValues else {
            protected.forEach { privacy.hide($0.id) }
            return
        }
        // Backgrounding already dropped the plaintext; decrypting again happens on return, not before.
        guard scenePhase == .active else { return }
        for field in protected {
            if let value = try? store.unlockedValue(of: field) { privacy.show(value, for: field.id) }
        }
    }

    private func copy(_ field: DocumentField) {
        Task {
            await handler.run { method in
                try await store.copyValue(
                    of: field, to: SecureClipboard(expiry: TimeInterval(clipboardSeconds)), method: method)
                showToast(String(localized: "Copied · clears in \(clipboardSeconds) s"))
            }
        }
    }

    private func edit() {
        Task {
            await handler.run { method in
                editingDraft = try await store.editableDraft(for: document, method: method)
            }
        }
    }

    /// The full-screen show mode, on the given version's pages (from a given page).
    private func show(_ version: DocumentVersion, from attachment: DocumentAttachment? = nil) {
        Task {
            await handler.run { method in
                let pages = try await VersionPages.load(version, from: store, method: method)
                // Damaged pages of the version are skipped, but the one asked for must be there.
                if let attachment, pages.firstPage[attachment.id] == nil { throw VaultError.corrupted }
                presenting = VersionPresentation(pages: pages, startAttachment: attachment?.id)
            }
        }
    }

    private func open(_ attachment: DocumentAttachment, fullScreen: Bool = false) {
        if fullScreen, let version = attachment.version {
            show(version, from: attachment)
            return
        }
        Task {
            await handler.run { method in
                let data: Data
                do {
                    data = try await store.attachmentData(attachment, method: method)
                } catch VaultError.corrupted {
                    damaged.insert(attachment.id)
                    throw VaultError.corrupted
                }
                guard let pdf = ImageProcessing.displayDocument(data, kind: attachment.kind) else {
                    throw VaultError.corrupted
                }
                var preview = AttachmentPreview(
                    title: attachment.label, document: pdf,
                    file: .attachment(data, kind: attachment.kind, documentTitle: document.title, label: attachment.label))
                if let version = attachment.version {
                    // The same show mode as from the row: the whole version from this page, versions switchable.
                    preview.showFullScreen = {
                        viewing = nil
                        Task {
                            try? await Task.sleep(for: .milliseconds(450))  // let the sheet go first
                            show(version, from: attachment)
                        }
                    }
                }
                viewing = preview
            }
        }
    }

    /// The PDF is built in memory and handed to the share sheet (Files, Mail, AirDrop, Print…).
    private func exportPDF() {
        exporting = true
        Task {
            defer { exporting = false }
            await handler.run { method in
                let content = try await store.exportContent(for: document, method: method)
                let data = DocumentPDF.render(content)
                sharing = ExportedFile(data: data, baseName: "\(document.title) - \(document.holderName)", type: .pdf)
            }
        }
    }

    private func delete() {
        do {
            try store.delete(document)
            dismiss()
        } catch {
            deleteError = true
        }
    }

    private func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(for: .seconds(2))
            if toast == text { toast = nil }
        }
    }
}

/// A detail. Tapping anywhere on it copies the value; the copy symbol only shows that it can.
struct FieldRow: View {
    let field: DocumentField
    let revealed: String?
    let onCopy: () -> Void

    private var shownValue: String? {
        let raw = field.isProtected ? revealed : field.plainValue
        guard let raw else { return nil }
        if field.kind == .date { return ISODay.display(raw) }
        return formatFieldForDisplay(kind: field.kind, value: raw)
    }

    var body: some View {
        Button(action: onCopy) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(field.displayLabel)
                        if field.isProtected { Image(systemName: "lock.fill").imageScale(.small) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let shownValue {
                        Text(shownValue)
                            .font(field.isProtected ? .body.monospaced() : .body)
                            .foregroundStyle(.primary)
                            .privacySensitive(field.isProtected)
                            .multilineTextAlignment(.leading)
                    } else {
                        Text(verbatim: "••••••••")
                            .font(.body.monospaced())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Hidden"))
                    }
                }
                Spacer()
                Image(systemName: "doc.on.doc")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Copies the value"))
        .accessibilityAction(named: Text("Copy \(field.displayLabel)"), onCopy)
        .accessibilityIdentifier("fieldRow.\(field.key)")
    }
}

struct AttachmentPreview: Identifiable {
    let id = UUID()
    let title: String
    let document: PDFDocument
    /// The original file (JPEG or PDF), for exporting.
    let file: ExportedFile
    /// Opens the version show mode instead of showing only this attachment full screen.
    var showFullScreen: (() -> Void)?
}

/// Decrypted content lives only in this view's memory and is dropped when it closes or the app backgrounds.
struct AttachmentViewer: View {
    @Environment(\.dismiss) private var dismiss
    let preview: AttachmentPreview
    @State private var sharing: ExportedFile?
    @State private var presenting = false

    var body: some View {
        NavigationStack {
            PDFKitView(document: preview.document)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(preview.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        Button { sharing = preview.file } label: { Label("Export", systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("exportAttachment")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button { if let show = preview.showFullScreen { show() } else { presenting = true } } label: {
                            Label("Show Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                        }
                        .accessibilityIdentifier("showFullScreen")
                    }
                }
                .sheet(item: $sharing) { ShareSheet(file: $0) }
                .fullScreenCover(isPresented: $presenting) { AttachmentPresenter(preview: preview) }
        }
    }
}

/// An attachment filling the screen on black, for showing it at a counter: the screen is brightened and kept
/// awake while it shows, and both are put back when it closes. Tap to show or hide the close button.
struct AttachmentPresenter: View {
    @Environment(\.dismiss) private var dismiss
    let preview: AttachmentPreview
    @State private var showsControls = true
    @State private var savedBrightness: CGFloat?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            PDFKitView(document: preview.document, background: .black, singlePage: true)
                .ignoresSafeArea()
                .onTapGesture { withAnimation { showsControls.toggle() } }
                .accessibilityLabel(Text(preview.title.isEmpty ? String(localized: "Attachment") : preview.title))
            if showsControls {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.2), in: Circle())
                }
                .padding()
                .accessibilityLabel(Text("Close"))
                .accessibilityIdentifier("closeFullScreen")
                .transition(.opacity)
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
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
}
