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
                if document.fields.contains(where: \.isProtected) {
                    Text("Protected details are encrypted on this device. Tap the eye to hide them. Copied values stay on this device and clear from the clipboard after \(clipboardSeconds) seconds, but apps you paste into keep what they receive.")
                }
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
        .sheet(item: $sharing) { ShareSheet(file: $0) }
        .overlay(alignment: .bottom) {
            if let toast { Toast(text: toast) }
        }
        .animation(.default, value: toast)
        .protectedActionAlerts(handler)
        .onChange(of: privacy.lockGeneration) {
            viewing = nil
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
        .onDisappear { document.fields.forEach { privacy.hide($0.id) } }
    }

    private var header: some View {
        Section {
            HStack(spacing: 16) {
                DocumentIcon(type: document.type, size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text(document.title).font(.title3.bold())
                    if document.title != document.type.localizedName {
                        Text(document.type.localizedName).foregroundStyle(.secondary)
                    }
                    Label(document.holderName, systemImage: "person").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var validity: some View {
        Section("Validity") {
            if template.issueDateKey != nil {
                LabeledContent("Issued", value: document.issueDate.map(ISODay.display) ?? "—")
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

    private var attachmentsSection: some View {
        Section("Attachments") {
            if document.attachments.isEmpty {
                Text("No scans or files").foregroundStyle(.secondary)
            }
            ForEach(document.sortedAttachments) { attachment in
                let available = store.attachmentFileExists(attachment)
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
                    if !available {
                        Button("Remove", role: .destructive) { try? store.deleteAttachment(attachment) }
                    }
                }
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

    private func open(_ attachment: DocumentAttachment) {
        Task {
            await handler.run { method in
                let data = try await store.attachmentData(attachment, method: method)
                guard let pdf = ImageProcessing.displayDocument(data, kind: attachment.kind) else {
                    throw VaultError.corrupted
                }
                viewing = AttachmentPreview(
                    title: attachment.label, document: pdf,
                    file: .attachment(data, kind: attachment.kind, documentTitle: document.title, label: attachment.label))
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
                        .privacySensitive(field.isProtected)
                        .textSelection(.disabled)
                } else {
                    Text(verbatim: "••••••••")
                        .font(.body.monospaced())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Hidden"))
                }
            }
            Spacer()
            Button(action: onCopy) { Image(systemName: "doc.on.doc") }
                .accessibilityLabel(Text("Copy \(field.displayLabel)"))
        }
        .buttonStyle(.borderless)
        .accessibilityElement(children: .contain)
    }
}

struct AttachmentPreview: Identifiable {
    let id = UUID()
    let title: String
    let document: PDFDocument
    /// The original file (JPEG or PDF), for exporting.
    let file: ExportedFile
}

/// Decrypted content lives only in this view's memory and is dropped when it closes or the app backgrounds.
struct AttachmentViewer: View {
    @Environment(\.dismiss) private var dismiss
    let preview: AttachmentPreview
    @State private var sharing: ExportedFile?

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
                }
                .sheet(item: $sharing) { ShareSheet(file: $0) }
        }
    }
}
