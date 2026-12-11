import DocWalletCore
import Foundation
import Observation
import SwiftData

enum StoreError: Error, Equatable {
    case holderRequired
    case forbiddenField
    case notFound
    /// A document keeps at least one version.
    case lastVersion
    case noPages
}

/// All persistence and the only route to protected plaintext.
///
/// Decryption helpers are `private` to this file. Every non-private API that releases a protected value or
/// an attachment requires an unlocked session (`unlock`, once per app session) or else authenticates for that
/// action. A backup export always authenticates afresh, because it releases everything at once.
@MainActor
@Observable
final class WalletStore {
    let context: ModelContext
    let privacy: PrivacySession
    @ObservationIgnored private let vault: Vault
    @ObservationIgnored private let attachmentStore: AttachmentStore
    @ObservationIgnored private let authenticator: Authenticating
    @ObservationIgnored private let reminders: ReminderScheduling?

    init(
        context: ModelContext, vault: Vault, attachmentsDirectory: URL, authenticator: Authenticating,
        privacy: PrivacySession, reminders: ReminderScheduling?
    ) {
        self.context = context
        self.vault = vault
        self.attachmentStore = AttachmentStore(directory: attachmentsDirectory, vault: vault)
        self.authenticator = authenticator
        self.privacy = privacy
        self.reminders = reminders
    }

    /// `nil` when the encryption key is available (created on first use).
    func vaultProblem() -> VaultError? { vault.checkAvailability() }

    // MARK: Holders

    @discardableResult
    func createHolder(name: String, notes: String = "") throws -> Holder {
        let holder = Holder(name: name.trimmingCharacters(in: .whitespacesAndNewlines), notes: notes)
        context.insert(holder)
        try context.save()
        return holder
    }

    func updateHolder(_ holder: Holder, name: String, notes: String, aliases: [String]? = nil) throws {
        holder.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        holder.notes = notes
        if let aliases { holder.aliases = Self.otherNames(aliases, excluding: holder.name) }
        try context.save()
    }

    /// Moves every document of `source` to `target`, keeps the names of `source` as other names of `target` and
    /// appends its notes, then removes `source`. Documents, attachments and reminders are unchanged apart from their holder.
    func mergeHolder(_ source: Holder, into target: Holder) throws {
        guard source.id != target.id else { return }
        let documents = source.documents
        // A new owner is a change to the document: a backup made before the merge has the old one.
        documents.forEach {
            $0.holder = target
            $0.updatedAt = .now
        }
        // Detach before deleting: the cascade rule would otherwise delete the moved documents.
        source.documents = []
        target.aliases = Self.otherNames(target.aliases + [source.name] + source.aliases, excluding: target.name)
        target.notes = Self.combinedNotes(target.notes, source.notes)
        context.delete(source)
        try saveOrRollback()
    }

    static func combinedNotes(_ notes: String, _ other: String) -> String {
        [notes, other].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")
    }

    /// Trimmed, non-empty, without duplicates or the person's own name.
    private static func otherNames(_ names: [String], excluding name: String) -> [String] {
        names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .reduce(into: []) { result, alias in
                if !alias.isEmpty && alias != name && !result.contains(alias) { result.append(alias) }
            }
    }

    /// Deletes the holder and, after confirmation in the UI, all of their documents.
    func deleteHolder(_ holder: Holder) throws {
        let documents = holder.documents
        let attachmentIDs = documents.flatMap { $0.attachments.map(\.id) }
        let documentIDs = documents.map(\.id)
        context.delete(holder)
        try saveOrRollback()
        removeFiles(attachmentIDs)
        documentIDs.forEach { reminders?.cancel(documentID: $0) }
    }

    func holders() throws -> [Holder] {
        try context.fetch(FetchDescriptor<Holder>(sortBy: [SortDescriptor(\.createdAt)]))
    }

    private func holder(id: UUID?) throws -> Holder? {
        guard let id else { return nil }
        return try context.fetch(FetchDescriptor<Holder>(predicate: #Predicate { $0.id == id })).first
    }

    // MARK: Documents

    func document(id: UUID) throws -> WalletDocument? {
        try context.fetch(FetchDescriptor<WalletDocument>(predicate: #Predicate { $0.id == id })).first
    }

    @discardableResult
    func save(_ draft: DocumentDraft) throws -> WalletDocument {
        // A proposed new person is created in the same save, so a failed or discarded draft adds nobody.
        let newHolder = draft.holderID == nil ? draft.newHolderName.map { Holder(name: $0) } : nil
        guard let holder = try newHolder ?? holder(id: draft.holderID) else { throw StoreError.holderRequired }
        guard !draft.hasForbiddenField else { throw StoreError.forbiddenField }
        // Any failure (sealing, file write, save) undoes every pending change and new file.
        var written: [UUID] = []
        // A value revealed before the edit may be outdated (or its field gone) afterwards.
        let revealedBefore = try draft.existingID.flatMap { try document(id: $0) }?.fields.map(\.id) ?? []
        do {
            if let newHolder { context.insert(newHolder) }
            if draft.remembersScannedName, let name = draft.nameToRemember(for: newHolder == nil ? holder : nil) {
                holder.aliases = Self.otherNames(holder.aliases + [name], excluding: holder.name)
            }
            let (document, removed) = try apply(draft, holder: holder, written: &written)
            try context.save()
            (revealedBefore + document.fields.map(\.id)).forEach { privacy.hide($0) }
            removeFiles(removed)
            reminders?.update(ReminderInfo(document))
            return document
        } catch {
            context.rollback()
            removeFiles(written)
            throw error
        }
    }

    /// Mutates the context to match the draft. Returns attachment ids whose files to delete after saving.
    private func apply(
        _ draft: DocumentDraft, holder: Holder, written: inout [UUID]
    ) throws -> (WalletDocument, removedAttachments: [UUID]) {
        let document: WalletDocument
        if let id = draft.existingID {
            guard let existing = try self.document(id: id) else { throw StoreError.notFound }
            document = existing
        } else {
            document = WalletDocument(typeRaw: draft.type.rawValue, title: "", holder: holder)
            context.insert(document)
        }
        document.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        document.holder = holder
        document.reminderDays = draft.reminderDays
        document.updatedAt = .now

        // Fields: update in place by id, insert new, delete removed.
        let existingFields = Dictionary(uniqueKeysWithValues: document.fields.map { ($0.id, $0) })
        var kept = Set<UUID>()
        var index = 0
        for f in draft.fields {
            let value = f.normalized
            let label = f.label.trimmingCharacters(in: .whitespaces)
            if value.isEmpty { continue }
            let isProtected = (f.isProtected || f.sensitivity.protectionRequired) && !draft.isDateIndexField(f)
            let field =
                existingFields[f.id]
                ?? DocumentField(
                    id: f.id, key: f.key, label: label, kindRaw: f.kind.rawValue,
                    sensitivityRaw: f.sensitivity.rawValue, isProtected: isProtected, isCustom: f.isCustom,
                    sortIndex: index)
            if existingFields[f.id] == nil {
                context.insert(field)
                field.document = document
            }
            field.label = f.isCustom ? (label.isEmpty ? String(localized: "Custom field") : label) : f.label
            field.isProtected = isProtected
            field.sortIndex = index
            if isProtected {
                field.sealedValue = try vault.seal(value, context: field.id)
                field.plainValue = nil
            } else {
                field.plainValue = value
                field.sealedValue = nil
            }
            kept.insert(field.id)
            index += 1
        }
        for (id, field) in existingFields where !kept.contains(id) { context.delete(field) }

        let template = draft.template
        func indexValue(_ key: String?) -> String? {
            guard let key, let f = draft.fields.first(where: { !$0.isCustom && $0.key == key }) else { return nil }
            return expiryDateFromValue(kind: f.kind, value: f.normalized)
        }
        document.issueDate = indexValue(template.issueDateKey)
        document.expiryDate = indexValue(template.expiryDateKey)

        // Versions: the draft's, in its order. Versions are only removed by `deleteVersion`.
        let existingVersions = Dictionary(uniqueKeysWithValues: document.versions.map { ($0.id, $0) })
        var versions: [UUID: DocumentVersion] = [:]
        for (i, v) in draft.versions.enumerated() {
            let model = existingVersions[v.id] ?? DocumentVersion(id: v.id, kindRaw: v.kind.rawValue, language: nil, label: "", sortIndex: i)
            if existingVersions[v.id] == nil {
                context.insert(model)
                model.document = document
            }
            set(model, kind: v.kind, language: v.language, label: v.label)
            model.sortIndex = i
            versions[v.id] = model
        }
        for (i, model) in document.versions.filter({ versions[$0.id] == nil }).sorted(by: { $0.sortIndex < $1.sortIndex }).enumerated() {
            model.sortIndex = draft.versions.count + i
        }

        // Attachments: new files are encrypted to disk before the save, and tracked for rollback. Each is
        // numbered within its version.
        let existingAttachments = Dictionary(uniqueKeysWithValues: document.attachments.map { ($0.id, $0) })
        var nextIndex: [UUID: Int] = [:]
        for a in draft.attachments {
            let versionID = draft.versionID(of: a)
            guard let version = versions[versionID] else { continue }
            let index = nextIndex[versionID, default: 0]
            nextIndex[versionID] = index + 1
            if let data = a.newData {
                try attachmentStore.write(data, id: a.id)
                written.append(a.id)
                let model = DocumentAttachment(
                    id: a.id, kindRaw: a.kind.rawValue, label: a.label, pageCount: a.pageCount,
                    byteCount: data.count, sortIndex: index)
                context.insert(model)
                model.document = document
                model.version = version
            } else if let model = existingAttachments[a.id] {
                model.label = a.label
                model.sortIndex = index
                model.version = version
            }
        }
        let keptAttachments = Set(draft.attachments.map(\.id))
        let removed = existingAttachments.keys.filter { !keptAttachments.contains($0) }
        removed.forEach { context.delete(existingAttachments[$0]!) }
        return (document, Array(removed))
    }

    func delete(_ document: WalletDocument) throws {
        let attachmentIDs = document.attachments.map(\.id)
        let id = document.id
        context.delete(document)
        try saveOrRollback()
        removeFiles(attachmentIDs)
        reminders?.cancel(documentID: id)
    }

    private func set(_ version: DocumentVersion, kind: VersionKind, language: String?, label: String) {
        version.kindRaw = kind.rawValue
        version.language = language.flatMap { normalizeLanguageTag(tag: $0) }
        version.label = normalizeVersionLabel(label: label) ?? ""
    }

    // MARK: Versions

    /// Adds a version with its pages (new, in memory) after the document's other versions. Its files are
    /// encrypted before the save; any failure removes them again and changes nothing.
    @discardableResult
    func addVersion(
        to document: WalletDocument, kind: VersionKind, language: String?, label: String, pages: [DraftAttachment]
    ) throws -> DocumentVersion {
        guard !pages.isEmpty, pages.allSatisfy({ $0.newData != nil }) else { throw StoreError.noPages }
        var written: [UUID] = []
        do {
            let version = DocumentVersion(
                kindRaw: kind.rawValue, language: nil, label: "",
                sortIndex: (document.versions.map(\.sortIndex).max() ?? -1) + 1)
            set(version, kind: kind, language: language, label: label)
            context.insert(version)
            version.document = document
            for (i, page) in pages.enumerated() {
                guard let data = page.newData else { continue }
                try attachmentStore.write(data, id: page.id)
                written.append(page.id)
                let model = DocumentAttachment(
                    id: page.id, kindRaw: page.kind.rawValue, label: page.label, pageCount: page.pageCount,
                    byteCount: data.count, sortIndex: i)
                context.insert(model)
                model.document = document
                model.version = version
            }
            document.updatedAt = .now
            try context.save()
            return version
        } catch {
            context.rollback()
            removeFiles(written)
            throw error
        }
    }

    func updateVersion(_ version: DocumentVersion, kind: VersionKind, language: String?, label: String) throws {
        set(version, kind: kind, language: language, label: label)
        version.document?.updatedAt = .now
        try saveOrRollback()
    }

    /// Puts the document's versions in the given order (ids of all of them).
    func reorderVersions(of document: WalletDocument, _ order: [UUID]) throws {
        let byID = Dictionary(uniqueKeysWithValues: document.versions.map { ($0.id, $0) })
        let ordered = order.compactMap { byID[$0] } + document.sortedVersions.filter { !order.contains($0.id) }
        for (i, version) in ordered.enumerated() { version.sortIndex = i }
        document.updatedAt = .now
        try saveOrRollback()
    }

    /// Deletes a version, its pages and their encrypted files. The last version of a document can't be deleted.
    func deleteVersion(_ version: DocumentVersion) throws {
        guard let document = version.document else { throw StoreError.notFound }
        guard document.versions.count > 1 else { throw StoreError.lastVersion }
        let attachmentIDs = version.attachments.map(\.id)
        let remaining = document.sortedVersions.filter { $0.id != version.id }
        version.attachments.forEach { context.delete($0) }
        context.delete(version)
        for (i, v) in remaining.enumerated() { v.sortIndex = i }
        document.updatedAt = .now
        try saveOrRollback()
        removeFiles(attachmentIDs)
    }

    /// Removes a single attachment whose file is missing or unreadable. Always user-initiated.
    func deleteAttachment(_ attachment: DocumentAttachment) throws {
        let id = attachment.id
        attachment.document?.updatedAt = .now
        context.delete(attachment)
        try saveOrRollback()
        removeFiles([id])
    }

    func attachmentFileExists(_ attachment: DocumentAttachment) -> Bool { attachmentStore.exists(attachment.id) }

    private func saveOrRollback() throws {
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    private func removeFiles(_ ids: [UUID]) {
        // A leftover file is ciphertext only; failing to delete it must not fail the user action.
        for id in ids { try? attachmentStore.delete(id) }
    }

    // MARK: Protected access (unlocked session, or authenticated per action)

    /// Unlocks the app for this session with one authentication.
    func unlock(method: AuthMethod = .biometrics) async throws {
        try await authenticate(String(localized: "Unlock DocWallet"), method, fresh: true)
        privacy.didUnlock()
    }

    /// `fresh` always prompts; otherwise an unlocked session counts as authenticated.
    private func authenticate(_ reason: String, _ method: AuthMethod, fresh: Bool = false) async throws {
        if !fresh && privacy.isUnlocked { return }
        privacy.isAuthenticating = true
        defer { privacy.isAuthenticating = false }
        try await authenticator.authenticate(reason: reason, method: method)
    }

    private func plaintext(of field: DocumentField) throws -> String {
        guard field.isProtected else { return field.plainValue ?? "" }
        guard let sealed = field.sealedValue else { return "" }
        return try vault.openString(sealed, context: field.id)
    }

    /// For showing values in an unlocked session. Never prompts: when locked it throws instead, so a view
    /// can't trigger an authentication of its own.
    func unlockedValue(of field: DocumentField) throws -> String {
        guard privacy.isUnlocked else { throw AuthError.cancelled }
        return try plaintext(of: field)
    }

    func revealValue(of field: DocumentField, method: AuthMethod = .biometrics) async throws -> String {
        try await authenticate(String(localized: "Reveal \(field.displayLabel)"), method)
        return try plaintext(of: field)
    }

    /// Copies without ever displaying the value.
    func copyValue(of field: DocumentField, to clipboard: SecureClipboard, method: AuthMethod = .biometrics) async throws {
        if field.isProtected {
            try await authenticate(String(localized: "Copy \(field.displayLabel)"), method)
        }
        clipboard.copy(try plaintext(of: field))
    }

    func attachmentData(_ attachment: DocumentAttachment, method: AuthMethod = .biometrics) async throws -> Data {
        try await authenticate(String(localized: "View \(attachment.label)"), method)
        return try attachmentStore.read(attachment.id)
    }

    /// Every page of a version, in order, for showing them together. Pages whose file is missing or can't be
    /// decrypted are left out, so one damaged page doesn't hide the others.
    func versionPages(
        _ version: DocumentVersion, method: AuthMethod = .biometrics
    ) async throws -> [(attachment: DocumentAttachment, data: Data)] {
        try await authenticate(String(localized: "View \(version.title)"), method)
        return version.sortedAttachments.compactMap { attachment in
            (try? attachmentStore.read(attachment.id)).map { (attachment, $0) }
        }
    }

    /// An attachment's bytes for an export, or nil when its file is missing or damaged, so one bad item doesn't
    /// block the whole export. Other errors (a missing key, an unreadable file) still throw.
    private func exportableAttachment(_ id: UUID) throws -> Data? {
        do {
            return try attachmentStore.read(id)
        } catch AttachmentError.missing {
            return nil
        } catch VaultError.corrupted {
            return nil
        }
    }

    /// A field's value for an export, or nil when its ciphertext is damaged.
    private func exportableValue(of field: DocumentField) throws -> String? {
        do {
            return try plaintext(of: field)
        } catch VaultError.corrupted {
            return nil
        }
    }

    /// Everything needed to export one document as a PDF: display-formatted details (protected values
    /// included) and the decrypted attachments. Needs an unlocked session, or authenticates for this action.
    /// Attachments whose file is missing or damaged, and details that can't be decrypted, are left out and
    /// counted.
    func exportContent(for document: WalletDocument, method: AuthMethod = .biometrics) async throws -> DocumentExportContent {
        try await authenticate(String(localized: "Export \(document.title)"), method)
        _ = try vault.key()  // a missing or bad key fails the export instead of skipping every item
        let template = document.type.template
        var rows: [DocumentExportContent.Row] = []
        if let key = template.issueDateKey, let issued = document.issueDate {
            rows.append(.init(label: template.fields.first { $0.key == key }?.localizedLabel ?? String(localized: "Issued"),
                              value: ISODay.display(issued)))
        }
        if let key = template.expiryDateKey, let expiry = document.expiryDate {
            rows.append(.init(label: template.fields.first { $0.key == key }?.localizedLabel ?? String(localized: "Expires"),
                              value: ISODay.display(expiry)))
        }
        var skippedFields = 0
        for field in document.sortedFields
        where field.isCustom || (field.key != template.issueDateKey && field.key != template.expiryDateKey) {
            guard let raw = try exportableValue(of: field) else {
                skippedFields += 1
                continue
            }
            guard !raw.isEmpty else { continue }
            let value = field.kind == .date ? ISODay.display(raw) : formatFieldForDisplay(kind: field.kind, value: raw)
            rows.append(.init(label: field.displayLabel, value: value))
        }
        // Every version, in order. With more than one, each page is captioned with its version too.
        let versions = document.sortedVersions
        if versions.count > 1 {
            rows.append(.init(label: String(localized: "Versions"), value: versions.map(\.title).joined(separator: "\n")))
        }
        var attachments: [DocumentExportContent.Attachment] = []
        var skippedAttachments = 0
        for version in versions {
            for attachment in version.sortedAttachments {
                guard let data = try exportableAttachment(attachment.id) else {
                    skippedAttachments += 1
                    continue
                }
                attachments.append(.init(
                    label: attachment.label, kind: attachment.kind, data: data,
                    version: versions.count > 1 ? version.title : nil))
            }
        }
        return DocumentExportContent(
            title: document.title, typeName: document.type.localizedName, holderName: document.holderName,
            rows: rows, attachments: attachments, skippedAttachments: skippedAttachments, skippedFields: skippedFields)
    }

    /// Editing exposes protected values, so it authenticates when the document has any.
    func editableDraft(for document: WalletDocument, method: AuthMethod = .biometrics) async throws -> DocumentDraft {
        if document.fields.contains(where: { $0.isProtected && $0.sealedValue != nil }) {
            try await authenticate(String(localized: "Edit \(document.title)"), method)
        }
        return try draft(for: document)
    }

    private func draft(for document: WalletDocument) throws -> DocumentDraft {
        let template = document.type.template
        var fields = try document.sortedFields.map { f in
            DraftField(
                id: f.id, key: f.key, label: f.label, kind: f.kind, sensitivity: f.sensitivity,
                isProtected: f.isProtected, isCustom: f.isCustom, value: try plaintext(of: f))
        }
        // Offer template fields that were left empty last time.
        for def in template.fields where !fields.contains(where: { !$0.isCustom && $0.key == def.key }) {
            fields.append(
                DraftField(
                    key: def.key, label: def.label, kind: def.kind, sensitivity: def.sensitivity,
                    isProtected: def.sensitivity.protectedByDefault, isCustom: false, value: ""))
        }
        let order = Dictionary(uniqueKeysWithValues: template.fields.enumerated().map { ($1.key, $0) })
        fields.sort { (a, b) in
            (a.isCustom ? Int.max : order[a.key] ?? Int.max) < (b.isCustom ? Int.max : order[b.key] ?? Int.max)
        }
        let attachments = document.sortedAttachments.map {
            DraftAttachment(
                id: $0.id, versionID: $0.version?.id, kind: $0.kind, label: $0.label, pageCount: $0.pageCount,
                newData: nil)
        }
        let versions = document.sortedVersions.map {
            DraftVersion(id: $0.id, kind: $0.kind, language: $0.language, label: $0.label)
        }
        return DocumentDraft(
            existingID: document.id, type: document.type, holderID: document.holder?.id, title: document.title,
            fields: fields, attachments: attachments, versions: versions, reminderDays: document.reminderDays)
    }

    // MARK: Reminders

    /// iOS keeps at most 64 pending local notifications per app.
    static let maxScheduledReminders = 60

    /// Brings the scheduled notifications in line with the documents: reminders are lost when notification
    /// permission was granted late, and iOS silently drops requests beyond its limit. Run at launch.
    ///
    /// Only reminders whose day is still ahead are (re)scheduled, the soonest-expiring documents first.
    /// A document already inside its reminder window is left alone, so opening the app never repeats a
    /// reminder that has fired; reminders of documents without one, or already expired, are cancelled.
    func rescheduleReminders(now: Date = .now) throws {
        guard let reminders else { return }
        let today = ISODay.string(from: now)
        func reminderDayIsAhead(_ document: WalletDocument) -> Bool {
            guard let days = document.reminderDays, let expiry = document.expiryDate.flatMap(ISODay.date),
                let day = ISODay.calendar.date(byAdding: .day, value: -days, to: expiry)
            else { return false }
            return day > now
        }
        let documents = try context.fetch(FetchDescriptor<WalletDocument>())
        documents
            .filter { $0.reminderDays == nil || ($0.expiryDate ?? "") < today }
            .forEach { reminders.cancel(documentID: $0.id) }
        documents
            .filter(reminderDayIsAhead)
            .sorted { ($0.expiryDate ?? "") < ($1.expiryDate ?? "") }
            .prefix(Self.maxScheduledReminders)
            .forEach { reminders.update(ReminderInfo($0)) }
    }

    // MARK: Backup

    struct BackupExport {
        let data: Data
        /// Attachments listed in the wallet whose encrypted file is gone or damaged; they aren't in the backup.
        let skippedAttachments: Int
        /// Fields whose encrypted value is damaged; they aren't in the backup.
        let skippedFields: Int
        /// When the wallet was read for this backup. Anything changed later is not in it.
        let snapshotAt: Date
        /// The restored-document markers this backup covers (see `AppSettings.restoredSinceBackupKey`).
        let coveredRestores: [String]
    }

    /// Documents the backup saved at `date` doesn't have in their current form: changed or added after it,
    /// or restored from another file since (those keep their older modification dates).
    func documentsChanged(since date: Date) throws -> Int {
        let restored = Set(UserDefaults.standard.stringArray(forKey: AppSettings.restoredSinceBackupKey) ?? [])
        return try context.fetch(FetchDescriptor<WalletDocument>())
            .filter { $0.updatedAt > date || restored.contains($0.id.uuidString) }
            .count
    }

    /// Call once the user has saved an exported backup file. Freshness is measured against the moment the
    /// wallet was read, not the moment the file was saved: changes made in between (the file picker can stay
    /// open, another window can edit) are not in the file and stay outstanding.
    func recordBackupSaved(_ backup: BackupExport) {
        let defaults = UserDefaults.standard
        defaults.set(backup.snapshotAt.timeIntervalSince1970, forKey: AppSettings.lastBackupKey)
        defaults.removeObject(forKey: AppSettings.backupBannerDismissedKey)
        let covered = Set(backup.coveredRestores)
        let outstanding = (defaults.stringArray(forKey: AppSettings.restoredSinceBackupKey) ?? []).filter { !covered.contains($0) }
        if outstanding.isEmpty {
            defaults.removeObject(forKey: AppSettings.restoredSinceBackupKey)
        } else {
            defaults.set(outstanding, forKey: AppSettings.restoredSinceBackupKey)
        }
    }

    func exportBackup(password: String, method: AuthMethod = .biometrics) async throws -> BackupExport {
        guard password.count >= BackupFile.minimumPasswordLength else { throw BackupError.weakPassword }
        try await authenticate(String(localized: "Export an encrypted backup"), method, fresh: true)
        let snapshotAt = Date.now
        let coveredRestores = UserDefaults.standard.stringArray(forKey: AppSettings.restoredSinceBackupKey) ?? []
        let holders = try holders()
        let documents = try context.fetch(FetchDescriptor<WalletDocument>())
        _ = try vault.key()  // a missing or bad key fails the export instead of skipping every item
        var files: [UUID: Data] = [:]
        var skippedAttachments = 0
        var skippedFields = 0
        // One missing or damaged item is left out and counted, so it can't block the only recovery path.
        let dtos = try documents.map { doc in
            for a in doc.attachments {
                if let data = try exportableAttachment(a.id) {
                    files[a.id] = data
                } else {
                    skippedAttachments += 1
                }
            }
            return DocumentDto(
                id: doc.id.uuidString, documentType: doc.type, holderId: doc.holder?.id.uuidString ?? "",
                title: doc.title, issueDate: doc.issueDate, expiryDate: doc.expiryDate,
                reminderDays: doc.reminderDays.map { UInt32(max(0, $0)) }, notes: nil,
                fields: try doc.sortedFields.compactMap { field -> FieldDto? in
                    guard let value = try exportableValue(of: field) else {
                        skippedFields += 1
                        return nil
                    }
                    return FieldDto(
                        key: field.key, label: field.label, kind: field.kind, sensitivity: field.sensitivity,
                        protected: field.isProtected, value: value)
                },
                versions: doc.sortedVersions.enumerated().map { i, v in
                    VersionDto(
                        id: v.id.uuidString, kind: v.kind, language: v.language, label: v.label.isEmpty ? nil : v.label,
                        sortIndex: UInt32(i),
                        attachments: v.sortedAttachments.filter { files[$0.id] != nil }.map {
                            AttachmentDto(id: $0.id.uuidString, kind: $0.kind, label: $0.label)
                        })
                },
                lifecycle: Lifecycle(
                    createdAt: Int64(doc.createdAt.timeIntervalSince1970),
                    updatedAt: Int64(doc.updatedAt.timeIntervalSince1970)))
        }
        let wallet = WalletDto(
            schemaVersion: walletSchemaVersion(),
            people: holders.map {
                PersonDto(
                    id: $0.id.uuidString, displayName: $0.name, notes: $0.notes.isEmpty ? nil : $0.notes,
                    aliases: $0.aliases)
            },
            documents: dtos)
        let json = try encodeWallet(wallet: wallet)
        // Key derivation and sealing take a noticeable moment: keep them off the main thread.
        let attachments = files
        let data = try await Task.detached(priority: .userInitiated) {
            try BackupFile.seal(walletJSON: json, attachments: attachments, password: password)
        }.value
        return BackupExport(
            data: data, skippedAttachments: skippedAttachments, skippedFields: skippedFields, snapshotAt: snapshotAt,
            coveredRestores: coveredRestores)
    }

    /// Adds holders and documents from a backup. Records whose id already exists are skipped, never overwritten.
    /// The restore is atomic: one save at the end, and any failure undoes every insert and new file.
    func importBackup(_ data: Data, password: String) async throws -> (holders: Int, documents: Int) {
        // Key derivation and decryption run off the main thread; the inserts below happen in one go on it.
        let (json, files) = try await Task.detached(priority: .userInitiated) {
            try BackupFile.open(data, password: password)
        }.value
        // Decryption takes a moment; a restore the user has cancelled meanwhile must not add anything.
        try Task.checkCancellation()
        let wallet = try decodeWallet(json: json)
        var restoredHolders: [UUID: Holder] = [:]
        var restoredDocuments: [WalletDocument] = []
        var written: [UUID] = []
        do {
            for p in wallet.people {
                guard let id = UUID(uuidString: p.id), try holder(id: id) == nil else { continue }
                let holder = Holder(id: id, name: p.displayName, notes: p.notes ?? "")
                holder.aliases = p.aliases
                context.insert(holder)
                restoredHolders[id] = holder
            }
            for d in wallet.documents {
                guard let id = UUID(uuidString: d.id), try document(id: id) == nil,
                    let holderID = UUID(uuidString: d.holderId),
                    let holder = try restoredHolders[holderID] ?? holder(id: holderID)
                else { continue }
                let doc = WalletDocument(
                    id: id, typeRaw: d.documentType.rawValue, title: d.title, holder: holder,
                    createdAt: Date(timeIntervalSince1970: TimeInterval(d.lifecycle.createdAt)))
                doc.updatedAt = Date(timeIntervalSince1970: TimeInterval(d.lifecycle.updatedAt))
                doc.issueDate = d.issueDate
                doc.expiryDate = d.expiryDate
                doc.reminderDays = d.reminderDays.map(Int.init)
                context.insert(doc)
                // Backups are untrusted input: card security codes are dropped just as `save(_:)` refuses them.
                let template = d.documentType.template
                for (i, f) in d.fields.enumerated() where !isForbiddenFieldLabel(label: f.label) {
                    // Imported metadata may raise but never lower a template field's sensitivity.
                    let floor = f.key == "custom" ? nil : template.fields.first { $0.key == f.key }?.sensitivity
                    let sensitivity = floor.map { $0.rank > f.sensitivity.rank ? $0 : f.sensitivity } ?? f.sensitivity
                    let isProtected = f.protected || sensitivity.protectionRequired
                    let field = DocumentField(
                        key: f.key, label: f.label, kindRaw: f.kind.rawValue, sensitivityRaw: sensitivity.rawValue,
                        isProtected: isProtected, isCustom: f.key == "custom", sortIndex: i)
                    if isProtected {
                        field.sealedValue = try vault.seal(f.value, context: field.id)
                    } else {
                        field.plainValue = f.value
                    }
                    context.insert(field)
                    field.document = doc
                }
                // The core reads both backup formats: a schema 1 document arrives as one Original version.
                // Versions and pages get new ids, like every restored file.
                for (vi, v) in d.versions.enumerated() {
                    let version = DocumentVersion(kindRaw: v.kind.rawValue, language: nil, label: "", sortIndex: vi)
                    set(version, kind: v.kind, language: v.language, label: v.label ?? "")
                    context.insert(version)
                    version.document = doc
                    var index = 0
                    for a in v.attachments {
                        guard let aid = UUID(uuidString: a.id), let bytes = files[aid] else { continue }
                        let newID = UUID()
                        try attachmentStore.write(bytes, id: newID)
                        written.append(newID)
                        let pages = a.kind == .pdf ? ImageProcessing.pdfPageCount(bytes) ?? 1 : 1
                        let model = DocumentAttachment(
                            id: newID, kindRaw: a.kind.rawValue, label: a.label ?? "", pageCount: pages,
                            byteCount: bytes.count, sortIndex: index)
                        context.insert(model)
                        model.document = doc
                        model.version = version
                        index += 1
                    }
                }
                restoredDocuments.append(doc)
            }
            try context.save()
        } catch {
            context.rollback()
            removeFiles(written)
            throw error
        }
        restoredDocuments.forEach { reminders?.update(ReminderInfo($0)) }
        if !restoredDocuments.isEmpty {
            let known = UserDefaults.standard.stringArray(forKey: AppSettings.restoredSinceBackupKey) ?? []
            UserDefaults.standard.set(
                known + restoredDocuments.map(\.id.uuidString), forKey: AppSettings.restoredSinceBackupKey)
        }
        return (restoredHolders.count, restoredDocuments.count)
    }

    // MARK: Reset

    /// Explicit, confirmed "erase all data" (also the only way out of a lost encryption key).
    func eraseEverything() throws {
        let attachmentIDs = try context.fetch(FetchDescriptor<DocumentAttachment>()).map(\.id)
        let documentIDs = try context.fetch(FetchDescriptor<WalletDocument>()).map(\.id)
        // Object by object: a batch delete can't nullify the attachment ↔ version relationship.
        try context.fetch(FetchDescriptor<DocumentAttachment>()).forEach { context.delete($0) }
        try context.fetch(FetchDescriptor<DocumentVersion>()).forEach { context.delete($0) }
        try context.fetch(FetchDescriptor<DocumentField>()).forEach { context.delete($0) }
        try context.fetch(FetchDescriptor<WalletDocument>()).forEach { context.delete($0) }
        try context.fetch(FetchDescriptor<Holder>()).forEach { context.delete($0) }
        try saveOrRollback()
        removeFiles(attachmentIDs)
        // Also files no record points to any more (e.g. left behind by an interrupted delete).
        attachmentStore.deleteAll()
        documentIDs.forEach { reminders?.cancel(documentID: $0) }
        try vault.destroyKey()
        UserDefaults.standard.removeObject(forKey: AppSettings.lastBackupKey)
        UserDefaults.standard.removeObject(forKey: AppSettings.backupBannerDismissedKey)
        UserDefaults.standard.removeObject(forKey: AppSettings.restoredSinceBackupKey)
        privacy.lock()
    }
}

extension ReminderInfo {
    init(_ doc: WalletDocument) {
        self.init(documentID: doc.id, title: doc.title, expiryDate: doc.expiryDate, daysBefore: doc.reminderDays)
    }
}
