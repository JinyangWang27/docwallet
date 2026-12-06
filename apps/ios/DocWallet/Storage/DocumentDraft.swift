import CoreGraphics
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

/// A version of the document as the editor sees it: its pages are the draft attachments with its id.
struct DraftVersion: Identifiable, Equatable {
    var id = UUID()
    var kind: VersionKind
    var language: String?
    var label: String = ""

    var title: String { VersionTitle.text(kind: kind, language: language, label: label) }
}

struct DraftAttachment: Identifiable {
    var id = UUID()
    /// The version these pages belong to; `nil` means the draft's first version.
    var versionID: UUID?
    var kind: AttachmentKind
    var label: String
    var pageCount: Int
    /// Bytes for attachments added in this editing session; `nil` for already-stored ones.
    var newData: Data?
    /// The pages text is read from, after the import review (straightened, rotated, chosen). `nil` reads every
    /// page of `newData` as it is; empty reads nothing. In memory only.
    var ocrImages: [CGImage]?
}

@Observable
final class DocumentDraft: Identifiable {
    let existingID: UUID?
    /// Fixed for saved documents; a new one can change type (see `retype`) until it is saved.
    private(set) var type: DocumentType
    var holderID: UUID?
    /// Set when a scanned name matched no holder. Saving (while `holderID` is nil) then adds a person named after
    /// the current name fields, so corrections to a misread name carry over.
    var proposesNewHolder = false
    /// The holder chosen before a scanned name picked a person (or proposed a new one), restored if a type
    /// change drops that name while the scan's pick still stands.
    private var holderBeforeScan: UUID?
    /// The holder a scanned name picked (`nil` for a proposed new person), and whether one did.
    private var holderFromScan: UUID?
    private var scanPickedHolder = false
    /// The holder is still the one a scanned name picked: the user hasn't chosen another since.
    private var holderIsFromScan: Bool { scanPickedHolder && holderID == holderFromScan }
    var newHolderName: String? {
        proposesNewHolder && !scannedName.isEmpty ? scannedName.capitalized : nil
    }
    private var scannedName: String {
        ["given_names", "surname"]
            .compactMap { key in fields.first { !$0.isCustom && $0.key == key }?.value }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }
    /// True once a scan filled in the name fields; the name can then be remembered for the chosen person.
    private(set) var hasScannedName = false
    /// The user's answer to "remember this name for <person>"; only used while `nameToRemember` offers one.
    var remembersScannedName = true
    var title: String
    var fields: [DraftField]
    /// Pages of every version; each version's pages are in this order. See `pages(of:)`.
    var attachments: [DraftAttachment]
    /// At least one. A new document starts with one Original version.
    var versions: [DraftVersion]
    var reminderDays: Int?
    /// The reminder a new document of this type starts with, to tell whether the user changed it.
    private var defaultReminderDays: Int?
    /// Text recognised from each new attachment, by attachment id, so changing the type or asking for
    /// suggestions again doesn't read the pages twice. In memory only, dropped with the draft.
    @ObservationIgnored var recognizedTexts: [UUID: String] = [:]

    init(
        existingID: UUID?, type: DocumentType, holderID: UUID?, title: String, fields: [DraftField],
        attachments: [DraftAttachment], versions: [DraftVersion] = [], reminderDays: Int?
    ) {
        self.existingID = existingID
        self.type = type
        self.holderID = holderID
        self.title = title
        self.fields = fields
        self.attachments = attachments
        self.versions = versions.isEmpty ? [DraftVersion(kind: .original)] : versions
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
        self.defaultReminderDays = reminderDays
    }

    var template: DocumentTemplate { type.template }

    /// Switches a new document to another type (a wrong guess from a scan, or a wrong pick). Fields the user
    /// typed carry over where the new type has the same field; values from a scan are dropped, since the scan
    /// is read again for the new type. Custom fields stay. A title still naming the old type follows the new one.
    func retype(to newType: DocumentType, defaultReminderDays: Int?) {
        guard existingID == nil, newType != type else { return }
        let oldName = type.localizedName
        let oldHadExpiry = template.expiryDateKey != nil
        let old = fields
        type = newType
        fields = newType.template.fields.map { def in
            var field = DraftField(
                key: def.key, label: def.label, kind: def.kind, sensitivity: def.sensitivity,
                isProtected: def.sensitivity.protectedByDefault, isCustom: false, value: "")
            if let typed = old.first(where: { !$0.isCustom && $0.key == def.key && !$0.value.isEmpty && !$0.fromScan }),
                typed.kind == def.kind
            {
                field.value = typed.value
                field.isProtected = typed.isProtected || def.sensitivity.protectionRequired
            }
            return field
        } + old.filter(\.isCustom)
        // A person matched or proposed from the scanned name has no name left once the new type lacks name
        // fields (or until the scan is read again for it): go back to the holder chosen before the scan. A
        // proposed person left without a name can't be saved, so that holder comes back even if it was picked.
        if scannedName.isEmpty && (holderIsFromScan || (proposesNewHolder && holderID == nil)) {
            proposesNewHolder = false
            holderID = holderBeforeScan
            scanPickedHolder = false
        }
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == oldName { title = newType.localizedName }
        // A reminder the user set (or turned off) stays when both types expire; otherwise the new type's default.
        let newDefault = newType.template.expiryDateKey == nil ? nil : defaultReminderDays
        let customised = oldHadExpiry && reminderDays != self.defaultReminderDays
        if !(customised && newDefault != nil) { reminderDays = newDefault }
        self.defaultReminderDays = newDefault
    }

    /// Labels of values the user entered that `retype(to:)` would drop, because the new type has no such field
    /// (or one of another kind). Scanned values aren't counted: they are read again for the new type.
    func valuesLost(byRetypingTo newType: DocumentType) -> [String] {
        let kept = Dictionary(newType.template.fields.map { ($0.key, $0.kind) }, uniquingKeysWith: { a, _ in a })
        return fields
            .filter { !$0.isCustom && !$0.value.isEmpty && !$0.fromScan && kept[$0.key] != $0.kind }
            .map(\.displayLabel)
    }

    /// Everything the user can change, to tell whether Cancel would lose anything.
    var contentSignature: [String] {
        [type.rawValue, holderID?.uuidString ?? "", title, String(reminderDays ?? -1), String(remembersScannedName)]
            + fields.map { "\($0.id)|\($0.label)|\($0.value)|\($0.isProtected)" }
            + attachments.map { "\($0.id)|\($0.label)|\($0.versionID?.uuidString ?? "")" }
            + versions.map { "\($0.id)|\($0.kind.rawValue)|\($0.language ?? "")|\($0.label)" }
    }

    // MARK: Versions

    /// The version an attachment belongs to (the first one when it names none or one that isn't there).
    func versionID(of attachment: DraftAttachment) -> UUID {
        if let id = attachment.versionID, versions.contains(where: { $0.id == id }) { return id }
        return versions[0].id
    }

    /// Indices into `attachments` of one version's pages, in order.
    func pageIndices(of versionID: UUID) -> [Int] {
        attachments.indices.filter { self.versionID(of: attachments[$0]) == versionID }
    }

    func version(of attachment: DraftAttachment) -> DraftVersion? {
        let id = versionID(of: attachment)
        return versions.first { $0.id == id }
    }

    /// New pages whose text may be read for suggestions: those of versions whose kind carries the document's own
    /// text (see `VersionKind.readsForSuggestions`). Pages added to a translation or attestation are never read.
    var readableNewAttachments: [DraftAttachment] {
        attachments.filter { $0.newData != nil && version(of: $0)?.kind.readsForSuggestions == true }
    }

    /// Removes pages of one version, by their offsets within that version.
    func removePages(of versionID: UUID, atOffsets offsets: IndexSet) {
        let indices = pageIndices(of: versionID)
        attachments.remove(atOffsets: IndexSet(offsets.compactMap { $0 < indices.count ? indices[$0] : nil }))
    }

    /// Moves pages within one version, with offsets within that version (as `onMove` gives them).
    func movePages(of versionID: UUID, fromOffsets source: IndexSet, toOffset destination: Int) {
        let indices = pageIndices(of: versionID)
        var pages = indices.map { attachments[$0] }
        pages.move(fromOffsets: source, toOffset: destination)
        for (slot, page) in zip(indices, pages) { attachments[slot] = page }
    }

    /// Appends pages to a version, labelled front, back, then numbered within that version.
    func addPages(_ pages: [DraftAttachment], to versionID: UUID) {
        for var page in pages {
            page.versionID = versionID
            page.label = nextAttachmentLabel(for: page.kind, in: versionID)
            attachments.append(page)
        }
    }

    /// Issue/expiry fields feed the plaintext index and reminders, so they cannot be protected.
    func isDateIndexField(_ field: DraftField) -> Bool {
        !field.isCustom && (field.key == template.issueDateKey || field.key == template.expiryDateKey)
    }

    var hasForbiddenField: Bool { fields.contains(where: \.hasForbiddenLabel) }

    var canSave: Bool {
        (holderID != nil || newHolderName != nil) && !title.trimmingCharacters(in: .whitespaces).isEmpty && !hasForbiddenField
    }

    func addCustomField() {
        fields.append(
            DraftField(
                key: "custom", label: "", kind: .text, sensitivity: .sensitive, isProtected: true, isCustom: true,
                value: ""))
    }

    /// Keeps recognised texts and lets go of the page images they were read from: with its text kept, an
    /// attachment is never read again, and full-size pages would otherwise stay in memory with the draft.
    func remember(_ texts: [UUID: String]) {
        recognizedTexts.merge(texts) { _, new in new }
        for i in attachments.indices where texts[attachments[i].id] != nil && attachments[i].ocrImages?.isEmpty == false {
            attachments[i].ocrImages = []
        }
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

    /// Applies scan suggestions; when they include a name, picks the holder for it (see `matchHolder`).
    func applyScan(_ suggestions: [FieldSuggestion], holders: [Holder]) {
        apply(suggestions)
        if suggestions.contains(where: { ["surname", "given_names"].contains($0.key) }) {
            hasScannedName = true
            matchHolder(in: holders)
        }
    }

    /// Fills fields from a scan without asking, but only where that can't lose anything the user entered:
    /// empty fields, and fields still holding an earlier scan's value unedited. A value the user entered stays
    /// theirs even when the scan agrees with it (marking it as scanned would let a later scan replace it); one
    /// the scan disagrees with is skipped and counted, so the UI can point to the review sheet.
    @discardableResult
    func autofill(_ suggestions: [FieldSuggestion], holders: [Holder]) -> (filled: Int, skipped: Int) {
        var usable: [FieldSuggestion] = []
        var skipped = 0
        for s in suggestions {
            guard let field = fields.first(where: { !$0.isCustom && $0.key == s.key }) else { continue }
            if field.value.isEmpty || field.fromScan {
                usable.append(s)
            } else if field.value != s.value {
                skipped += 1
            }
        }
        applyScan(usable, holders: holders)
        return (usable.count, skipped)
    }

    /// The scanned name when it isn't one `holder` is known by yet (e.g. a passport in Latin letters for a
    /// person saved under a nickname or in another script). Saving can add it to the person's other names, so
    /// the next scan finds them.
    func nameToRemember(for holder: Holder?) -> String? {
        guard hasScannedName, let holder else { return nil }
        let scanned = Self.nameWords(scannedName)
        guard !scanned.isEmpty, !Self.names(of: holder).contains(where: { Self.nameWords($0) == scanned }) else { return nil }
        return scannedName.capitalized
    }

    private static func names(of holder: Holder) -> [String] { [holder.name] + holder.aliases }

    /// Selects the one holder whose name, or one of their other names, has the same words as the given names
    /// and surname (any order, ignoring case and accents). Several matches keep the current holder (or none). No match
    /// proposes a new person "Given Surname" for a new document, added only when it is saved. A document that
    /// already belongs to someone stays with them: a rescan must never move it.
    func matchHolder(in holders: [Holder]) {
        let scanned = Self.nameWords(scannedName)
        guard !scanned.isEmpty else { return }
        let matches = holders.filter { Self.names(of: $0).contains { Self.nameWords($0) == scanned } }
        if matches.count == 1 {
            pickHolderFromScan(matches[0].id)
            proposesNewHolder = false
        } else if matches.isEmpty {
            guard existingID == nil else { return }
            pickHolderFromScan(nil)
            proposesNewHolder = true
        } else {
            // Several people match: keep an explicit choice, never add yet another person.
            proposesNewHolder = false
        }
    }

    /// The user picked a holder: that choice stands, even if it is the person the scan picked.
    func chooseHolder(_ id: UUID?) {
        holderID = id
        scanPickedHolder = false
    }

    /// Remembers the holder chosen before the first of a run of scan picks, so `retype` can go back to it. No
    /// holder (the proposed new person, chosen again in the picker) is no fallback: the last one is kept.
    private func pickHolderFromScan(_ id: UUID?) {
        if !holderIsFromScan { holderBeforeScan = holderID ?? holderBeforeScan }
        holderID = id
        holderFromScan = id
        scanPickedHolder = true
    }

    /// Sorted, so word order doesn't matter but repeated words do ("Ali Ali" isn't "Ali").
    private static func nameWords(_ name: String) -> [String] {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter }
            .map(String.init)
            .sorted()
    }

    /// Default label for the next attachment of a version (the first by default): front, back, then numbered pages.
    func nextAttachmentLabel(for kind: AttachmentKind, in versionID: UUID? = nil) -> String {
        if kind == .pdf { return String(localized: "PDF") }
        let version = versionID ?? versions[0].id
        let images = attachments.filter { $0.kind == .image && self.versionID(of: $0) == version }.count
        switch images {
        case 0: return String(localized: "Front")
        case 1: return String(localized: "Back")
        default: return String(localized: "Page \(images + 1)")
        }
    }
}
