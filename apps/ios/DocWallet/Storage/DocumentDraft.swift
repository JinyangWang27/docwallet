import DocWalletCore
import Foundation
import Observation

/// Editable in-memory copy of a document. Plaintext of protected values only exists here after an
/// authenticated unlock, and is dropped with the draft.
struct DraftField: Identifiable, Equatable {
    var id = UUID()
    var key: String
    var label: String
    var kind: FieldKind
    var sensitivity: Sensitivity
    var isProtected: Bool
    var isCustom: Bool
    var value: String
    /// The value suggested by a scan, if one was applied.
    var scannedValue: String?

    /// Filled from a scan and not edited since: the UI asks the user to check it.
    var fromScan: Bool { scannedValue != nil && scannedValue == value }

    var displayLabel: String { isCustom ? label : localizedFieldLabel(label) }
    var normalized: String { normalizeField(kind: kind, value: value) }
    var issue: ValidationIssue? { validateField(kind: kind, value: normalized) }
    var hasForbiddenLabel: Bool { isCustom && isForbiddenFieldLabel(label: label) }
}

struct DraftAttachment: Identifiable {
    var id = UUID()
    var kind: AttachmentKind
    var label: String
    var pageCount: Int
    /// Bytes for attachments added in this editing session; `nil` for already-stored ones.
    var newData: Data?
}

@Observable
final class DocumentDraft: Identifiable {
    let existingID: UUID?
    let type: DocumentType
    var holderID: UUID?
    var title: String
    var fields: [DraftField]
    var attachments: [DraftAttachment]
    var reminderDays: Int?

    init(
        existingID: UUID?, type: DocumentType, holderID: UUID?, title: String, fields: [DraftField],
        attachments: [DraftAttachment], reminderDays: Int?
    ) {
        self.existingID = existingID
        self.type = type
        self.holderID = holderID
        self.title = title
        self.fields = fields
        self.attachments = attachments
        self.reminderDays = reminderDays
    }

    /// A new document pre-populated with the core template for `type`.
    convenience init(type: DocumentType, holderID: UUID?, defaultReminderDays: Int?) {
        let template = type.template
        let fields = template.fields.map {
            DraftField(
                key: $0.key, label: $0.label, kind: $0.kind, sensitivity: $0.sensitivity,
                isProtected: $0.sensitivity.protectedByDefault, isCustom: false, value: "")
        }
        self.init(
            existingID: nil, type: type, holderID: holderID, title: type.localizedName, fields: fields,
            attachments: [], reminderDays: template.expiryDateKey == nil ? nil : defaultReminderDays)
    }

    var template: DocumentTemplate { type.template }

    /// Issue/expiry fields feed the plaintext index and reminders, so they cannot be protected.
    func isDateIndexField(_ field: DraftField) -> Bool {
        !field.isCustom && (field.key == template.issueDateKey || field.key == template.expiryDateKey)
    }

    var hasForbiddenField: Bool { fields.contains(where: \.hasForbiddenLabel) }

    var canSave: Bool {
        holderID != nil && !title.trimmingCharacters(in: .whitespaces).isEmpty && !hasForbiddenField
    }

    func addCustomField() {
        fields.append(
            DraftField(
                key: "custom", label: "", kind: .text, sensitivity: .sensitive, isProtected: true, isCustom: true,
                value: ""))
    }

    /// Applies OCR suggestions the user accepted. Never overwrites a value the user typed differently
    /// without being asked: callers pass only suggestions the user selected.
    func apply(_ suggestions: [FieldSuggestion]) {
        for s in suggestions {
            guard let i = fields.firstIndex(where: { !$0.isCustom && $0.key == s.key }) else { continue }
            fields[i].value = s.value
            fields[i].scannedValue = s.value
        }
    }

    /// Default label for the next attachment: front, back, then numbered pages.
    func nextAttachmentLabel(for kind: AttachmentKind) -> String {
        if kind == .pdf { return String(localized: "PDF") }
        let images = attachments.filter { $0.kind == .image }.count
        switch images {
        case 0: return String(localized: "Front")
        case 1: return String(localized: "Back")
        default: return String(localized: "Page \(images + 1)")
        }
    }
}
