import DocWalletCore
import Foundation
import SwiftUI

// Swift-side conveniences over the UniFFI types from the Rust core.
// Domain rules (templates, validation, MRZ, expiry) live in Rust; this file only
// adds persistence identifiers, localized names and symbols.

extension DocumentType: @retroactive Identifiable {
    public var id: String { rawValue }

    /// Fetched from the core once: these are read for every row on every render.
    static let all: [DocumentType] = documentTypes()
    private static let templates = Dictionary(uniqueKeysWithValues: all.map { ($0, documentTemplate(documentType: $0)) })
    private static let byRawValue = Dictionary(uniqueKeysWithValues: all.map { ($0.rawValue, $0) })

    var rawValue: String {
        switch self {
        case .passport: "passport"
        case .nationalId: "national_id"
        case .residencePermit: "residence_permit"
        case .visa: "visa"
        case .drivingLicence: "driving_licence"
        case .bankCard: "bank_card"
        case .insuranceCard: "insurance_card"
        case .birthCertificate: "birth_certificate"
        case .marriageCertificate: "marriage_certificate"
        case .degree: "degree"
        case .policeClearance: "police_clearance"
        case .professionalLicence: "professional_licence"
        case .other: "other"
        }
    }

    init?(rawValue: String) {
        guard let match = DocumentType.byRawValue[rawValue] else { return nil }
        self = match
    }

    var template: DocumentTemplate { DocumentType.templates[self] ?? documentTemplate(documentType: self) }

    var localizedName: String {
        switch self {
        case .passport: String(localized: "Passport")
        case .nationalId: String(localized: "National ID Card")
        case .residencePermit: String(localized: "Residence Permit")
        case .visa: String(localized: "Visa")
        case .drivingLicence: String(localized: "Driving Licence")
        case .bankCard: String(localized: "Bank Card")
        case .insuranceCard: String(localized: "Insurance Card")
        case .birthCertificate: String(localized: "Birth Certificate")
        case .marriageCertificate: String(localized: "Marriage Certificate")
        case .degree: String(localized: "Degree / Diploma")
        case .policeClearance: String(localized: "Police Clearance Certificate")
        case .professionalLicence: String(localized: "Professional Licence")
        case .other: String(localized: "Other Document")
        }
    }

    var symbol: String {
        switch self {
        case .passport: "book.closed"
        case .nationalId: "person.text.rectangle"
        case .residencePermit: "house.and.flag"
        case .visa: "airplane"
        case .drivingLicence: "car"
        case .bankCard: "creditcard"
        case .insuranceCard: "cross.case"
        case .birthCertificate: "doc.text"
        case .marriageCertificate: "heart.text.square"
        case .degree: "graduationcap"
        case .policeClearance: "checkmark.shield"
        case .professionalLicence: "briefcase"
        case .other: "doc"
        }
    }

    var category: DocumentCategory { template.category }
}

extension DocumentCategory: @retroactive Identifiable {
    public var id: String { localizedName }

    static let all: [DocumentCategory] = [.identity, .travel, .driving, .finance, .insurance, .civil, .education, .other]

    var localizedName: String {
        switch self {
        case .identity: String(localized: "Identity")
        case .travel: String(localized: "Travel & Residence")
        case .driving: String(localized: "Driving")
        case .finance: String(localized: "Finance")
        case .insurance: String(localized: "Insurance")
        case .civil: String(localized: "Certificates")
        case .education: String(localized: "Education & Career")
        case .other: String(localized: "Other")
        }
    }

    /// Card colours, top to bottom. Dark enough that white text on them keeps at least 4.5:1 contrast, in
    /// light and dark mode alike.
    var cardColors: (top: Color, bottom: Color) {
        let pair: (UInt32, UInt32) =
            switch self {
            case .identity: (0x2D6BD3, 0x1B4B9E)
            case .travel: (0x13808A, 0x0B5C63)
            case .driving: (0xB8571A, 0x8E3E0D)
            case .finance: (0x5A50C8, 0x3B3396)
            case .insurance: (0xBE3470, 0x8F1F50)
            case .civil: (0x86613F, 0x5F4329)
            case .education: (0x3A7D2C, 0x285A1E)
            case .other: (0x5E6676, 0x434A57)
            }
        return (Color(hex: pair.0), Color(hex: pair.1))
    }

    var tint: Color { cardColors.top }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension FieldKind {
    static let all: [FieldKind] = [
        .text, .name, .date, .monthYear, .country, .documentNumber, .cardNumber, .iban, .bic, .sex, .address,
        .phone, .mrz,
    ]

    var rawValue: String { String(describing: self) }

    init?(rawValue: String) {
        guard let match = FieldKind.all.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = match
    }

    var isMultiline: Bool { self == .address || self == .mrz }
}

extension Sensitivity {
    static let all: [Sensitivity] = [.public, .sensitive, .highlySensitive]

    var rawValue: String { String(describing: self) }

    init?(rawValue: String) {
        guard let match = Sensitivity.all.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = match
    }

    /// Order from least to most sensitive.
    var rank: Int { Sensitivity.all.firstIndex(of: self)! }

    /// Mirrors `Sensitivity::protected_by_default` in the core.
    var protectedByDefault: Bool { self != .public }
    /// Mirrors `Sensitivity::protection_required` in the core.
    var protectionRequired: Bool { self == .highlySensitive }
}

extension AttachmentKind {
    var rawValue: String { String(describing: self) }

    init?(rawValue: String) {
        guard let match = [AttachmentKind.image, .pdf].first(where: { $0.rawValue == rawValue }) else { return nil }
        self = match
    }
}

extension ValidationIssue {
    var message: String {
        switch self {
        case .invalidDate: String(localized: "Not a valid date")
        case .invalidMonthYear: String(localized: "Use MM/YY")
        case .invalidCountryCode: String(localized: "Use a 2–3 letter country code")
        case .invalidCharacters: String(localized: "Contains unexpected characters")
        case .invalidLength: String(localized: "Unexpected length")
        case .invalidChecksum: String(localized: "Check digits don't match — please re-check")
        case .invalidSex: String(localized: "Use M, F or X")
        }
    }
}

/// ISO `YYYY-MM-DD` civil dates in the Gregorian calendar and the current time zone, whatever calendar the user
/// has chosen (dates of documents are days, not instants).
enum ISODay {
    static let calendar = Calendar(identifier: .gregorian)

    static func string(from date: Date) -> String {
        let c = calendar.dateComponents(in: .current, from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Strict: only a real `YYYY-MM-DD` day. `Calendar` alone would roll "2030-02-31" over to March and
    /// accept a half-typed "2030-12-2", so the result must print back as the same string.
    static func date(from iso: String) -> Date? {
        let parts = iso.split(separator: "-", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard iso.utf8.count == 10, parts.count == 3,
            let date = calendar.date(
                from: DateComponents(timeZone: .current, year: parts[0], month: parts[1], day: parts[2])),
            string(from: date) == iso
        else { return nil }
        return date
    }

    static var today: String { string(from: .now) }

    static func display(_ iso: String) -> String {
        date(from: iso).map { $0.formatted(date: .abbreviated, time: .omitted) } ?? iso
    }
}

extension FieldDefinition {
    var localizedLabel: String {
        localizedFieldLabel(label)
    }
}

/// Template labels come from the core in English and double as String Catalog keys.
func localizedFieldLabel(_ label: String) -> String {
    Bundle.main.localizedString(forKey: label, value: label, table: nil)
}

extension ExpiryStatus {
    static func of(expiry: String?, warningDays: Int) -> ExpiryStatus {
        expiryStatus(expiry: expiry, today: ISODay.today, warningDays: UInt32(max(0, warningDays)))
    }

    var needsAttention: Bool {
        switch self {
        case .expiringSoon, .expired: true
        case .valid, .noExpiry: false
        }
    }
}

extension VersionKind: @retroactive Identifiable {
    public var id: String { rawValue }

    static let all: [VersionKind] = versionKinds()

    /// The stable name stored in SwiftData (from the core).
    var rawValue: String { versionKindName(kind: self) }

    var localizedName: String {
        switch self {
        case .original: String(localized: "Original")
        case .attestation: String(localized: "Attestation")
        case .translation: String(localized: "Translation")
        case .certifiedCopy: String(localized: "Certified Copy")
        case .other: String(localized: "Other")
        }
    }

    var symbol: String {
        switch self {
        case .original: "doc.text"
        case .attestation: "seal"
        case .translation: "character.book.closed"
        case .certifiedCopy: "doc.on.doc"
        case .other: "doc"
        }
    }

    /// See `VersionKind::reads_for_suggestions` in the core.
    var readsForSuggestions: Bool { versionKindReadsForSuggestions(kind: self) }
}

/// Names of BCP 47 language tags, from the system's locale data (nothing is bundled).
enum LanguageNames {
    /// Offered first when choosing a version's language (from the core).
    static let common: [String] = documentLanguages()

    /// The language the app's text is shown in (not necessarily the region's language).
    static var appLocale: Locale { Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en") }

    /// Every language the system has a name for, as two-letter codes, sorted by their name in the app's language.
    static var all: [String] {
        let locale = appLocale
        return Locale.LanguageCode.isoLanguageCodes.map(\.identifier)
            .filter { $0.count == 2 && locale.localizedString(forLanguageCode: $0) != nil }
            .sorted { localized($0).localizedStandardCompare(localized($1)) == .orderedAscending }
    }

    /// In the app's language, e.g. "Arabic" or "阿拉伯语".
    static func localized(_ tag: String) -> String {
        appLocale.localizedString(forIdentifier: tag) ?? tag
    }

    /// In the language itself, e.g. "العربية" or "中文": what is printed on the pages.
    static func native(_ tag: String) -> String {
        Locale(identifier: tag).localizedString(forIdentifier: tag) ?? localized(tag)
    }
}

extension DocumentVersion {
    /// "Translation · العربية", or just the kind without a language. A label, when set, is added after it.
    var title: String { VersionTitle.text(kind: kind, language: language, label: label) }
    /// The same for VoiceOver, with the language named in the app's language.
    var accessibilityTitle: String { VersionTitle.text(kind: kind, language: language, label: label, spoken: true) }
}

enum VersionTitle {
    static func text(kind: VersionKind, language: String?, label: String, spoken: Bool = false) -> String {
        var parts = [kind.localizedName]
        if let language { parts.append(spoken ? LanguageNames.localized(language) : LanguageNames.native(language)) }
        if !label.isEmpty { parts.append(label) }
        return parts.joined(separator: spoken ? ", " : " · ")
    }
}
