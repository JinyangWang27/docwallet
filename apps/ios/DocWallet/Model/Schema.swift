import DocWalletCore
import Foundation
import SwiftData

typealias Holder = DocWalletSchema.Holder
typealias WalletDocument = DocWalletSchema.WalletDocument
typealias DocumentField = DocWalletSchema.DocumentField
typealias DocumentAttachment = DocWalletSchema.DocumentAttachment

/// The persisted schema. Once a build with real data has shipped, freeze this as a named version and add the
/// next one plus a migration stage rather than editing these models.
enum DocWalletSchema: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] {
        [Holder.self, WalletDocument.self, DocumentField.self, DocumentAttachment.self]
    }

    @Model
    final class Holder {
        @Attribute(.unique) var id: UUID
        var name: String
        var notes: String
        /// Other names for this person (from combining people), matched when scanning.
        var aliases: [String] = []
        var createdAt: Date
        @Relationship(deleteRule: .cascade, inverse: \WalletDocument.holder)
        var documents: [WalletDocument] = []

        init(id: UUID = UUID(), name: String, notes: String = "", createdAt: Date = .now) {
            self.id = id
            self.name = name
            self.notes = notes
            self.createdAt = createdAt
        }
    }

    /// Plaintext columns here are non-sensitive index metadata only (type, title, dates, holder).
    @Model
    final class WalletDocument {
        @Attribute(.unique) var id: UUID
        var typeRaw: String
        var title: String
        var holder: Holder?
        /// ISO `YYYY-MM-DD`; sorts lexicographically.
        var issueDate: String?
        var expiryDate: String?
        /// Days before expiry to remind; `nil` means no reminder.
        var reminderDays: Int?
        var createdAt: Date
        var updatedAt: Date
        @Relationship(deleteRule: .cascade, inverse: \DocumentField.document)
        var fields: [DocumentField] = []
        @Relationship(deleteRule: .cascade, inverse: \DocumentAttachment.document)
        var attachments: [DocumentAttachment] = []

        init(id: UUID = UUID(), typeRaw: String, title: String, holder: Holder?, createdAt: Date = .now) {
            self.id = id
            self.typeRaw = typeRaw
            self.title = title
            self.holder = holder
            self.createdAt = createdAt
            self.updatedAt = createdAt
        }
    }

    /// Exactly one of `plainValue` / `sealedValue` is set. Protected values exist only as AES-GCM ciphertext.
    @Model
    final class DocumentField {
        @Attribute(.unique) var id: UUID
        var key: String
        var label: String
        var kindRaw: String
        var sensitivityRaw: String
        var isProtected: Bool
        var isCustom: Bool
        var sortIndex: Int
        var plainValue: String?
        var sealedValue: Data?
        var document: WalletDocument?

        init(
            id: UUID = UUID(), key: String, label: String, kindRaw: String, sensitivityRaw: String,
            isProtected: Bool, isCustom: Bool, sortIndex: Int
        ) {
            self.id = id
            self.key = key
            self.label = label
            self.kindRaw = kindRaw
            self.sensitivityRaw = sensitivityRaw
            self.isProtected = isProtected
            self.isCustom = isCustom
            self.sortIndex = sortIndex
        }
    }

    /// Metadata only; the encrypted bytes live in `AttachmentStore` keyed by `id`.
    @Model
    final class DocumentAttachment {
        @Attribute(.unique) var id: UUID
        var kindRaw: String
        var label: String
        var pageCount: Int
        var byteCount: Int
        var sortIndex: Int
        var createdAt: Date
        var document: WalletDocument?

        init(id: UUID = UUID(), kindRaw: String, label: String, pageCount: Int, byteCount: Int, sortIndex: Int) {
            self.id = id
            self.kindRaw = kindRaw
            self.label = label
            self.pageCount = pageCount
            self.byteCount = byteCount
            self.sortIndex = sortIndex
            self.createdAt = .now
        }
    }
}

enum DocWalletMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [DocWalletSchema.self] }
    static var stages: [MigrationStage] { [] }
}

extension WalletDocument {
    var type: DocumentType { DocumentType(rawValue: typeRaw) ?? .other }
    var sortedFields: [DocumentField] { fields.sorted { $0.sortIndex < $1.sortIndex } }
    var sortedAttachments: [DocumentAttachment] { attachments.sorted { $0.sortIndex < $1.sortIndex } }
    var expiryStatus: ExpiryStatus {
        .of(expiry: expiryDate, warningDays: reminderDays ?? AppSettings.defaultReminderDays(for: type) ?? 30)
    }
    var holderName: String { holder?.name ?? String(localized: "Unknown holder") }
}

extension DocumentField {
    var kind: FieldKind { FieldKind(rawValue: kindRaw) ?? .text }
    var sensitivity: Sensitivity { Sensitivity(rawValue: sensitivityRaw) ?? .highlySensitive }
    var hasValue: Bool { isProtected ? sealedValue != nil : !(plainValue ?? "").isEmpty }
    var displayLabel: String { isCustom ? label : localizedFieldLabel(label) }
}

extension DocumentAttachment {
    var kind: AttachmentKind { AttachmentKind(rawValue: kindRaw) ?? .image }
}
