import DocWalletCore
import SwiftData
import XCTest

@testable import DocWallet

/// Document versions: the SwiftData migration from schema 1, the store's version operations, the OCR rule and
/// backups in both formats.
@MainActor
final class VersionTests: XCTestCase {
    private var wallet: TestWallet!
    private var store: WalletStore { wallet.store }

    override func setUp() async throws {
        wallet = try TestWallet()
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: AppSettings.restoredSinceBackupKey)
        wallet.cleanUp()
    }

    private func page(_ text: String, label: String = "") -> DraftAttachment {
        DraftAttachment(kind: .image, label: label, pageCount: 1, newData: Data(text.utf8))
    }

    private func saveCertificate(pages: [String] = ["cert-front", "cert-back"]) throws -> WalletDocument {
        let holder = try store.createHolder(name: "Sam Sample")
        let draft = DocumentDraft(type: .marriageCertificate, holderID: holder.id, defaultReminderDays: nil)
        draft.set("certificate_number", "MC-0001")
        draft.addPages(pages.map { page($0) }, to: draft.versions[0].id)
        return try store.save(draft)
    }

    private func encryptedFiles(in wallet: TestWallet) throws -> [String: Data] {
        let urls = try FileManager.default.contentsOfDirectory(at: wallet.location.attachments, includingPropertiesForKeys: nil)
        return Dictionary(uniqueKeysWithValues: try urls.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    // MARK: SwiftData migration

    /// A store written by the schema before versions (frozen as `DocWalletSchemaV1`) opens with the current
    /// schema: each document's attachments form one Original version in their old order, and the encrypted
    /// files are untouched (same bytes, same ids, so the same associated data).
    func testMigrationFromSchema1GroupsAttachmentsIntoOneOriginalVersion() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "dw-migration-\(UUID().uuidString)")
        let keyStore = InMemoryKeyStore()
        let location = DataLocation(root: root)
        try location.prepare()
        let vault = Vault(keyStore: keyStore, markerURL: location.vaultMarker)
        let attachmentFiles = AttachmentStore(directory: location.attachments, vault: vault)
        let certificateID = UUID()
        let emptyID = UUID()
        // Stored out of order on purpose: the order is the sort index, not insertion.
        let pages: [(id: UUID, sortIndex: Int, bytes: Data)] = [
            (UUID(), 2, Data("third page".utf8)), (UUID(), 0, Data("first page".utf8)), (UUID(), 1, Data("second page".utf8)),
        ]
        let fieldID = UUID()
        do {
            let schema = Schema(versionedSchema: DocWalletSchemaV1.self)
            let container = try ModelContainer(
                for: schema, configurations: ModelConfiguration(schema: schema, url: location.store))
            let context = container.mainContext
            let holder = DocWalletSchemaV1.Holder(name: "Sam Sample")
            context.insert(holder)
            let doc = DocWalletSchemaV1.WalletDocument(
                id: certificateID, typeRaw: DocumentType.marriageCertificate.rawValue, title: "Marriage", holder: holder)
            context.insert(doc)
            let field = DocWalletSchemaV1.DocumentField(
                id: fieldID, key: "certificate_number", label: "Certificate number", kindRaw: FieldKind.documentNumber.rawValue,
                sensitivityRaw: Sensitivity.sensitive.rawValue, isProtected: true, isCustom: false, sortIndex: 0)
            field.sealedValue = try vault.seal("MC-0001", context: fieldID)
            context.insert(field)
            field.document = doc
            for p in pages {
                try attachmentFiles.write(p.bytes, id: p.id)
                let a = DocWalletSchemaV1.DocumentAttachment(
                    id: p.id, kindRaw: AttachmentKind.image.rawValue, label: "Page \(p.sortIndex + 1)", pageCount: 1,
                    byteCount: p.bytes.count, sortIndex: p.sortIndex)
                context.insert(a)
                a.document = doc
            }
            let empty = DocWalletSchemaV1.WalletDocument(
                id: emptyID, typeRaw: DocumentType.passport.rawValue, title: "Passport", holder: holder)
            context.insert(empty)
            try context.save()
        }
        let before = try FileManager.default.contentsOfDirectory(at: location.attachments, includingPropertiesForKeys: nil)
            .reduce(into: [String: Data]()) { $0[$1.lastPathComponent] = try Data(contentsOf: $1) }
        XCTAssertEqual(before.count, 3)

        let migrated = try TestWallet(root: root, keyStore: keyStore)
        defer { migrated.cleanUp() }
        let doc = try XCTUnwrap(migrated.store.document(id: certificateID))
        XCTAssertEqual(doc.versions.count, 1)
        let version = try XCTUnwrap(doc.versions.first)
        let rule = legacyVersion(documentId: certificateID.uuidString, attachments: [])
        XCTAssertEqual(version.id, certificateID, "the core's rule: the version takes the document's id")
        XCTAssertEqual(version.id.uuidString, rule.id)
        XCTAssertEqual(version.kind, .original)
        XCTAssertNil(version.language)
        XCTAssertEqual(version.label, "")
        XCTAssertEqual(version.sortIndex, 0)
        XCTAssertEqual(version.sortedAttachments.map(\.id), pages.sorted { $0.sortIndex < $1.sortIndex }.map(\.id))
        XCTAssertEqual(doc.sortedAttachments.map(\.label), ["Page 1", "Page 2", "Page 3"])
        XCTAssertTrue(doc.attachments.allSatisfy { $0.version?.id == version.id && $0.document?.id == doc.id })

        // A document without attachments gets its (empty) Original version too.
        let empty = try XCTUnwrap(migrated.store.document(id: emptyID))
        XCTAssertEqual(empty.versions.map(\.id), [emptyID])
        XCTAssertTrue(empty.versions[0].attachments.isEmpty)

        // The encrypted files weren't rewritten, and they still open with their ids as associated data.
        XCTAssertEqual(try encryptedFiles(in: migrated), before)
        for p in pages {
            let attachment = try XCTUnwrap(doc.attachments.first { $0.id == p.id })
            let data = try await migrated.store.attachmentData(attachment)
            XCTAssertEqual(data, p.bytes)
        }
        let number = try XCTUnwrap(doc.fields.first)
        let value = try await migrated.store.revealValue(of: number)
        XCTAssertEqual(value, "MC-0001")

        // Opening again changes nothing (the repair pass at launch is a no-op).
        XCTAssertFalse(try DocWalletMigrationPlan.groupUnversionedAttachments(in: migrated.container.mainContext))
        try migrated.reopen()
        XCTAssertEqual(try migrated.container.mainContext.fetchCount(FetchDescriptor<DocumentVersion>()), 2)
    }

    // MARK: Store

    func testNewDocumentHasOneOriginalVersionWithItsPages() throws {
        let doc = try saveCertificate()
        XCTAssertEqual(doc.versions.count, 1)
        XCTAssertEqual(doc.versions[0].kind, .original)
        XCTAssertEqual(doc.sortedAttachments.map(\.label), ["Front", "Back"])
        XCTAssertEqual(doc.sortedAttachments.map(\.sortIndex), [0, 1])
    }

    func testAddEditReorderAndDeleteVersions() async throws {
        let doc = try saveCertificate()
        let original = doc.versions[0]
        let translation = try store.addVersion(
            to: doc, kind: .translation, language: "AR", label: "  Legal   translation ",
            pages: [page("tr-1", label: "Page 1"), page("tr-2", label: "Page 2"), page("tr-3", label: "Page 3")])
        let attestation = try store.addVersion(to: doc, kind: .attestation, language: nil, label: "", pages: [page("sticker")])
        XCTAssertEqual(doc.sortedVersions.map(\.id), [original.id, translation.id, attestation.id])
        XCTAssertEqual(translation.language, "ar", "the core canonicalizes the tag")
        XCTAssertEqual(translation.label, "Legal translation")
        XCTAssertEqual(translation.sortedAttachments.map(\.label), ["Page 1", "Page 2", "Page 3"])
        XCTAssertEqual(doc.attachments.count, 6)
        XCTAssertEqual(doc.fields.count, 1, "fields are the document's, never copied per version")
        let pages = try await store.versionPages(translation)
        XCTAssertEqual(pages.map(\.data), ["tr-1", "tr-2", "tr-3"].map { Data($0.utf8) })
        // Only ciphertext on disk.
        for data in try encryptedFiles(in: wallet).values { XCTAssertNil(data.range(of: Data("tr-".utf8))) }

        XCTAssertThrowsError(try store.addVersion(to: doc, kind: .other, language: nil, label: "", pages: [])) {
            XCTAssertEqual($0 as? StoreError, .noPages)
        }

        try store.updateVersion(attestation, kind: .certifiedCopy, language: "zh_hans", label: "Notary")
        XCTAssertEqual(attestation.kind, .certifiedCopy)
        XCTAssertEqual(attestation.language, "zh-Hans")
        try store.updateVersion(attestation, kind: .attestation, language: "not a language!", label: "")
        XCTAssertNil(attestation.language)

        try store.reorderVersions(of: doc, [attestation.id, original.id, translation.id])
        XCTAssertEqual(doc.sortedVersions.map(\.id), [attestation.id, original.id, translation.id])
        XCTAssertEqual(doc.sortedVersions.map(\.sortIndex), [0, 1, 2])

        let translationFiles = translation.attachments.map(\.id)
        try store.deleteVersion(translation)
        XCTAssertEqual(doc.sortedVersions.map(\.id), [attestation.id, original.id])
        XCTAssertEqual(doc.sortedVersions.map(\.sortIndex), [0, 1])
        XCTAssertEqual(doc.attachments.count, 3)
        let left = try encryptedFiles(in: wallet).keys
        for id in translationFiles { XCTAssertFalse(left.contains("\(id.uuidString).dwenc"), "deleted with its version") }
        XCTAssertEqual(left.count, 3)

        try store.deleteVersion(attestation)
        XCTAssertThrowsError(try store.deleteVersion(original)) { XCTAssertEqual($0 as? StoreError, .lastVersion) }

        // Everything survives a relaunch (models of the old context mustn't be touched after it).
        let (documentID, originalID) = (doc.id, original.id)
        try wallet.reopen()
        let reopened = try XCTUnwrap(wallet.store.document(id: documentID))
        XCTAssertEqual(reopened.versions.map(\.id), [originalID])
        XCTAssertEqual(reopened.sortedAttachments.map(\.label), ["Front", "Back"])
    }

    func testEditingKeepsPagesInTheirVersionsAndAddsToTheChosenOne() async throws {
        let doc = try saveCertificate()
        let translation = try store.addVersion(
            to: doc, kind: .translation, language: "ar", label: "", pages: [page("tr-1", label: "Front")])
        let draft = try await store.editableDraft(for: doc)
        XCTAssertEqual(draft.versions.map(\.id), doc.sortedVersions.map(\.id))
        XCTAssertEqual(draft.pageIndices(of: translation.id).count, 1)
        draft.addPages([page("tr-2")], to: translation.id)
        XCTAssertEqual(draft.attachments.last?.label, "Back", "labels count the pages of that version only")
        // Reorder the original's pages; the translation's stay put.
        draft.movePages(of: draft.versions[0].id, fromOffsets: [1], toOffset: 0)
        try store.save(draft)
        XCTAssertEqual(doc.sortedVersions[0].sortedAttachments.map(\.label), ["Back", "Front"])
        XCTAssertEqual(translation.sortedAttachments.map(\.label), ["Front", "Back"])
        XCTAssertEqual(translation.sortedAttachments.map(\.sortIndex), [0, 1])
        XCTAssertEqual(doc.sortedVersions.map(\.kind), [.original, .translation])
    }

    /// OCR rule: new pages of a translation or attestation are never read for details; an original's are.
    func testOnlyOriginalAndCertifiedCopyPagesAreReadForSuggestions() {
        let draft = DocumentDraft(type: .marriageCertificate, holderID: nil, defaultReminderDays: nil)
        let translation = DraftVersion(kind: .translation, language: "ar")
        let attestation = DraftVersion(kind: .attestation)
        let copy = DraftVersion(kind: .certifiedCopy)
        draft.versions += [translation, attestation, copy]
        draft.addPages([page("o")], to: draft.versions[0].id)
        draft.addPages([page("t")], to: translation.id)
        draft.addPages([page("a")], to: attestation.id)
        draft.addPages([page("c")], to: copy.id)
        XCTAssertEqual(draft.readableNewAttachments.map { String(decoding: $0.newData!, as: UTF8.self) }, ["o", "c"])
        XCTAssertFalse(VersionKind.translation.readsForSuggestions)
        XCTAssertTrue(VersionKind.original.readsForSuggestions)
    }

    func testPDFExportIncludesEveryVersionInOrder() async throws {
        let doc = try saveCertificate(pages: ["cert-front"])
        try store.addVersion(to: doc, kind: .translation, language: "ar", label: "", pages: [page("tr-1", label: "Page 1")])
        let content = try await store.exportContent(for: doc)
        XCTAssertEqual(content.attachments.map(\.data), [Data("cert-front".utf8), Data("tr-1".utf8)])
        XCTAssertEqual(content.attachments.map(\.version), [
            VersionTitle.text(kind: .original, language: nil, label: ""),
            VersionTitle.text(kind: .translation, language: "ar", label: ""),
        ])
        XCTAssertEqual(content.attachments[1].caption, "\(VersionKind.translation.localizedName) · العربية · Page 1")
        XCTAssertTrue(content.rows.contains { $0.label == String(localized: "Versions") })
        // One version: captions and rows as before versions.
        let single = try saveCertificate(pages: ["x"])
        let plain = try await store.exportContent(for: single)
        XCTAssertNil(plain.attachments[0].version)
        XCTAssertFalse(plain.rows.contains { $0.label == String(localized: "Versions") })
    }

    // MARK: Backup

    func testBackupRoundTripKeepsVersions() async throws {
        let doc = try saveCertificate()
        try store.addVersion(to: doc, kind: .attestation, language: nil, label: "MOFA", pages: [page("sticker")])
        try store.addVersion(
            to: doc, kind: .translation, language: "ar", label: "", pages: [page("tr-1"), page("tr-2"), page("tr-3")])
        let backup = try await store.exportBackup(password: "correct horse").data

        let other = try TestWallet()
        defer { other.cleanUp() }
        let counts = try await other.store.importBackup(backup, password: "correct horse")
        XCTAssertEqual(counts.documents, 1)
        let restored = try XCTUnwrap(other.store.document(id: doc.id))
        let versions = restored.sortedVersions
        XCTAssertEqual(versions.map(\.kind), [.original, .attestation, .translation])
        XCTAssertEqual(versions.map(\.language), [nil, nil, "ar"])
        XCTAssertEqual(versions.map(\.label), ["", "MOFA", ""])
        XCTAssertEqual(versions.map { $0.attachments.count }, [2, 1, 3])
        var restoredPages: [Data] = []
        for v in versions { restoredPages += try await other.store.versionPages(v).map(\.data) }
        XCTAssertEqual(restoredPages, ["cert-front", "cert-back", "sticker", "tr-1", "tr-2", "tr-3"].map { Data($0.utf8) })
    }

    /// A backup written before versions (schema 1: a flat attachment list per document) still restores, as one
    /// Original version with the attachments in their order.
    func testRestoreSchema1Backup() async throws {
        let personID = UUID().uuidString
        let documentID = UUID()
        let pages = [(UUID(), "first"), (UUID(), "second")]
        let attachments = pages.map { #"{"id":"\#($0.0.uuidString)","kind":"image","label":"\#($0.1)"}"# }
            .joined(separator: ",")
        let json = """
            {"schema_version":1,"people":[{"id":"\(personID)","display_name":"Sam"}],
            "documents":[{"id":"\(documentID.uuidString)","document_type":"marriage_certificate","holder_id":"\(personID)",
            "title":"Marriage","fields":[],"attachments":[\(attachments)],
            "lifecycle":{"created_at":0,"updated_at":0}}]}
            """
        let files = Dictionary(uniqueKeysWithValues: pages.map { ($0.0, Data($0.1.utf8)) })
        let backup = try BackupFile.seal(walletJSON: json, attachments: files, password: "password1", iterations: 1_000)

        let counts = try await store.importBackup(backup, password: "password1")
        XCTAssertEqual(counts.documents, 1)
        let doc = try XCTUnwrap(store.document(id: documentID))
        XCTAssertEqual(doc.versions.count, 1)
        let version = doc.versions[0]
        XCTAssertEqual(version.kind, .original)
        XCTAssertNil(version.language)
        XCTAssertEqual(version.sortedAttachments.map(\.label), ["first", "second"])
        let data = try await store.versionPages(version).map(\.data)
        XCTAssertEqual(data, [Data("first".utf8), Data("second".utf8)])
    }

    func testBackupWritesTheCurrentSchema() async throws {
        _ = try saveCertificate()
        let backup = try await store.exportBackup(password: "correct horse").data
        let (json, _) = try BackupFile.open(backup, password: "correct horse")
        XCTAssertTrue(json.contains(#""schema_version":\#(walletSchemaVersion())"#))
        XCTAssertTrue(json.contains(#""versions":[{"#))
        XCTAssertEqual(walletSchemaVersion(), 2)
    }
}
