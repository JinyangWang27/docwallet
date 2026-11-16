import DocWalletCore
import PDFKit
import SwiftUI

struct DocumentDetailView: View {
    @Environment(WalletStore.self) private var store
    @Environment(PrivacySession.self) private var privacy
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSettings.clipboardSecondsKey) private var clipboardSeconds = Int(SecureClipboard.defaultExpiry)
    let document: WalletDocument

    @State private var handler = ProtectedActionHandler()
    @State private var editingDraft: DocumentDraft?
    @State private var viewing: AttachmentPreview?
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
                        revealed: privacy.revealed[field.id],
                        onReveal: { reveal(field) },
                        onHide: { privacy.hide(field.id) },
                        onCopy: { copy(field) })
                }
            } header: {
                Text("Details")
            } footer: {
                if document.fields.contains(where: \.isProtected) {
                    Text("Protected details need \(Biometry.name) to reveal or copy. Copied values stay on this device and clear from the clipboard after \(clipboardSeconds) seconds, but apps you paste into keep what they receive.")
                }
            }
            attachmentsSection
        }
        .navigationTitle(document.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { edit() }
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
        .overlay(alignment: .bottom) {
            if let toast { Toast(text: toast) }
        }
        .animation(.default, value: toast)
        .protectedActionAlerts(handler)
        .onChange(of: privacy.lockGeneration) { viewing = nil }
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

    private func reveal(_ field: DocumentField) {
        Task {
            await handler.run { method in
                let value = try await store.revealValue(of: field, method: method)
                privacy.reveal(value, for: field.id)
            }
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
                viewing = AttachmentPreview(title: attachment.label, document: pdf)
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
    let onReveal: () -> Void
    let onHide: () -> Void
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
            if field.isProtected {
                Button(action: revealed == nil ? onReveal : onHide) {
                    Image(systemName: revealed == nil ? "eye" : "eye.slash")
                }
                .accessibilityLabel(revealed == nil ? Text("Reveal \(field.displayLabel)") : Text("Hide \(field.displayLabel)"))
            }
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
}

/// Decrypted content lives only in this view's memory and is dropped when it closes or the app backgrounds.
struct AttachmentViewer: View {
    @Environment(\.dismiss) private var dismiss
    let preview: AttachmentPreview

    var body: some View {
        NavigationStack {
            PDFKitView(document: preview.document)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(preview.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
    }
}
