import DocWalletCore
import Foundation
import SwiftData

typealias DocWalletSchema = DocWalletSchemaV2
typealias Holder = DocWalletSchema.Holder
typealias WalletDocument = DocWalletSchema.WalletDocument
typealias DocumentField = DocWalletSchema.DocumentField
typealias DocumentVersion = DocWalletSchema.DocumentVersion
typealias DocumentAttachment = DocWalletSchema.DocumentAttachment

/// Schema 1.0.0, as shipped before document versions. Frozen: never edit these models. They exist so stores
/// created by earlier builds can be migrated (see `DocWalletMigrationPlan`).
enum DocWalletSchemaV1: VersionedSchema {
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

/// The current schema: attachments are grouped into versions of their document. Builds with real data have
/// shipped, so a change means a new frozen version plus a migration stage, never an edit of these models.
enum DocWalletSchemaV2: VersionedSchema {
    static let versionIdentifier = Schema.Version(2, 0, 0)
    static var models: [any PersistentModel.Type] {
        [Holder.self, WalletDocument.self, DocumentField.self, DocumentVersion.self, DocumentAttachment.self]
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
        /// Every page of every version (each attachment also belongs to one of `versions`).
        @Relationship(deleteRule: .cascade, inverse: \DocumentAttachment.document)
        var attachments: [DocumentAttachment] = []
        /// At least one. Fields, dates and the reminder above are shared by all of them.
        @Relationship(deleteRule: .cascade, inverse: \DocumentVersion.document)
        var versions: [DocumentVersion] = []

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

    /// One set of pages of a document: the original, an attestation, a translation… (kinds and their stored
    /// names come from the core's `VersionKind`). Pages only: no fields, dates or expiry of its own.
    @Model
    final class DocumentVersion {
        @Attribute(.unique) var id: UUID
        var kindRaw: String
        /// BCP 47 tag, `nil` when not set.
        var language: String?
        /// Optional short label; empty when not set.
        var label: String
        var sortIndex: Int
        var createdAt: Date
        var document: WalletDocument?
        @Relationship(deleteRule: .cascade, inverse: \DocumentAttachment.version)
        var attachments: [DocumentAttachment] = []

        init(id: UUID = UUID(), kindRaw: String, language: String?, label: String, sortIndex: Int) {
            self.id = id
            self.kindRaw = kindRaw
            self.language = language
            self.label = label
            self.sortIndex = sortIndex
            self.createdAt = .now
        }
    }

    /// Metadata only; the encrypted bytes live in `AttachmentStore` keyed by `id`. `sortIndex` orders the pages
    /// within their version.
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
        var version: DocumentVersion?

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
    static var schemas: [any VersionedSchema.Type] { [DocWalletSchemaV1.self, DocWalletSchemaV2.self] }
    static var stages: [MigrationStage] { [v1ToV2] }

    /// Adds versions. The new entity and relationships are added by SwiftData; afterwards every document's
    /// attachments are put into one Original version (`groupUnversionedAttachments`). Only metadata changes:
    /// attachment ids, and so their encrypted files and the associated data they are sealed with, stay as
    /// they are, and nothing is decrypted.
    static let v1ToV2 = MigrationStage.custom(
        fromVersion: DocWalletSchemaV1.self, toVersion: DocWalletSchemaV2.self, willMigrate: nil,
        didMigrate: { context in
            try groupUnversionedAttachments(in: context)
        })

    /// The core's migration rule (`legacyVersion`), applied to stored documents: a document without versions
    /// gets one Original version with no language or label, whose id is the document's id. Attachments not in
    /// a version yet join their document's first version, after its pages and in their own order. Idempotent,
    /// so the app also runs it at launch to repair anything a migration left behind. Returns whether anything
    /// changed.
    @discardableResult
    static func groupUnversionedAttachments(in context: ModelContext) throws -> Bool {
        var changed = false
        for document in try context.fetch(FetchDescriptor<WalletDocument>()) {
            let loose = document.attachments.filter { $0.version == nil }.sorted { $0.sortIndex < $1.sortIndex }
            guard document.versions.isEmpty || !loose.isEmpty else { continue }
            changed = true
            let version: DocumentVersion
            if let first = document.sortedVersions.first {
                version = first
            } else {
                let rule = legacyVersion(documentId: document.id.uuidString, attachments: [])
                version = DocumentVersion(
                    id: UUID(uuidString: rule.id) ?? document.id, kindRaw: versionKindName(kind: rule.kind),
                    language: rule.language, label: rule.label ?? "", sortIndex: Int(rule.sortIndex))
                context.insert(version)
                version.document = document
            }
            let start = (version.attachments.map(\.sortIndex).max() ?? -1) + 1
            for (i, attachment) in loose.enumerated() {
                attachment.version = version
                attachment.sortIndex = start + i
            }
        }
        if changed { try context.save() }
        return changed
    }
}

extension WalletDocument {
    var type: DocumentType { DocumentType(rawValue: typeRaw) ?? .other }
    var sortedFields: [DocumentField] { fields.sorted { $0.sortIndex < $1.sortIndex } }
    var sortedVersions: [DocumentVersion] { versions.sorted { $0.sortIndex < $1.sortIndex } }
    /// Every page, version by version.
    var sortedAttachments: [DocumentAttachment] { sortedVersions.flatMap(\.sortedAttachments) }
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

extension DocumentVersion {
    var kind: VersionKind { versionKindFromName(name: kindRaw) ?? .other }
    var sortedAttachments: [DocumentAttachment] { attachments.sorted { $0.sortIndex < $1.sortIndex } }
    /// Pages, counting every page of a PDF.
    var pageCount: Int { attachments.reduce(0) { $0 + max(1, $1.pageCount) } }
}

extension DocumentAttachment {
    var kind: AttachmentKind { AttachmentKind(rawValue: kindRaw) ?? .image }
}
