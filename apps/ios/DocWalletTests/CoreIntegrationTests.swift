import DocWalletCore
import XCTest

@testable import DocWallet

/// Calls the real Rust core through the UniFFI bindings.
final class CoreIntegrationTests: XCTestCase {
    func testTemplatesComeFromRust() {
        XCTAssertEqual(DocumentType.all.count, 13)
        let passport = DocumentType.passport.template
        XCTAssertEqual(passport.category, .identity)
        XCTAssertEqual(passport.expiryDateKey, "expiry_date")
        let number = passport.fields.first { $0.key == "document_number" }
        XCTAssertEqual(number?.sensitivity, .highlySensitive)
        XCTAssertTrue(number!.sensitivity.protectionRequired)
        XCTAssertEqual(passport.fields.first { $0.key == "issuing_country" }?.sensitivity, .public)
        XCTAssertFalse(DocumentType.bankCard.template.fields.contains { $0.key.contains("cvv") })
    }

    func testEducationAndClearanceTypes() {
        // Persisted raw values: never change them.
        XCTAssertEqual(DocumentType.degree.rawValue, "degree")
        XCTAssertEqual(DocumentType.policeClearance.rawValue, "police_clearance")
        XCTAssertEqual(DocumentType.professionalLicence.rawValue, "professional_licence")
        XCTAssertEqual(DocumentType.degree.category, .education)
        XCTAssertEqual(DocumentType.professionalLicence.category, .education)
        XCTAssertEqual(DocumentType.policeClearance.category, .civil)
        for type in DocumentType.all { XCTAssertTrue(DocumentCategory.all.contains(type.category), "\(type)") }
        XCTAssertNil(AppSettings.suggestedReminderDays(for: .degree))
        XCTAssertEqual(AppSettings.suggestedReminderDays(for: .policeClearance), 30)
        XCTAssertEqual(AppSettings.suggestedReminderDays(for: .professionalLicence), 90)
        XCTAssertNil(DocumentType.degree.template.expiryDateKey)
        let common = commonDocumentTypes()
        XCTAssertFalse(common.contains(.degree) || common.contains(.policeClearance) || common.contains(.professionalLicence))
        let detected = detectDocumentType(ocrText: "无犯罪记录证明", today: "2026-06-01")
        XCTAssertEqual(detected?.documentType, .policeClearance)
    }

    func testRawValueRoundTrips() {
        for type in DocumentType.all { XCTAssertEqual(DocumentType(rawValue: type.rawValue), type) }
        for kind in FieldKind.all { XCTAssertEqual(FieldKind(rawValue: kind.rawValue), kind) }
        for s in Sensitivity.all { XCTAssertEqual(Sensitivity(rawValue: s.rawValue), s) }
    }

    /// The raw values are stored in SwiftData, and an unknown one silently falls back to a default. They come
    /// from the generated case names, so a rename in the core or in UniFFI would re-type stored data: pin the
    /// literals. The exhaustive switches stop compiling when a case is added, so `all` must be updated too.
    func testPersistedRawValuesArePinned() {
        func stored(_ kind: FieldKind) -> String {
            switch kind {
            case .text: "text"
            case .name: "name"
            case .date: "date"
            case .monthYear: "monthYear"
            case .country: "country"
            case .documentNumber: "documentNumber"
            case .cardNumber: "cardNumber"
            case .iban: "iban"
            case .bic: "bic"
            case .sex: "sex"
            case .address: "address"
            case .phone: "phone"
            case .mrz: "mrz"
            }
        }
        func stored(_ sensitivity: Sensitivity) -> String {
            switch sensitivity {
            case .public: "public"
            case .sensitive: "sensitive"
            case .highlySensitive: "highlySensitive"
            }
        }
        func stored(_ kind: AttachmentKind) -> String {
            switch kind {
            case .image: "image"
            case .pdf: "pdf"
            }
        }
        XCTAssertEqual(Set(FieldKind.all.map(stored)).count, 13, "every case of the switch above, once")
        for kind in FieldKind.all {
            XCTAssertEqual(kind.rawValue, stored(kind))
            XCTAssertEqual(FieldKind(rawValue: stored(kind)), kind)
        }
        XCTAssertEqual(Set(Sensitivity.all.map(stored)).count, 3)
        for s in Sensitivity.all {
            XCTAssertEqual(s.rawValue, stored(s))
            XCTAssertEqual(Sensitivity(rawValue: stored(s)), s)
        }
        for kind in [AttachmentKind.image, .pdf] {
            XCTAssertEqual(kind.rawValue, stored(kind))
            XCTAssertEqual(AttachmentKind(rawValue: stored(kind)), kind)
        }
    }

    func testNormalizationAndValidation() {
        XCTAssertEqual(normalizeField(kind: .cardNumber, value: "4111 1111 1111 1111"), Fixture.cardNumber)
        XCTAssertNil(validateField(kind: .cardNumber, value: Fixture.cardNumber))
        XCTAssertEqual(validateField(kind: .cardNumber, value: "4111111111111112"), .invalidChecksum)
        XCTAssertNil(validateField(kind: .iban, value: Fixture.iban))
        XCTAssertEqual(normalizeField(kind: .date, value: "01.02.2030"), "2030-02-01")
        XCTAssertEqual(formatFieldForDisplay(kind: .cardNumber, value: Fixture.cardNumber), "4111 1111 1111 1111")
        XCTAssertTrue(isForbiddenFieldLabel(label: "CVV"))
        XCTAssertFalse(isForbiddenFieldLabel(label: "Notes"))
    }

    func testMRZParsing() throws {
        let result = try XCTUnwrap(parseMrz(text: "noise\n" + Fixture.mrz, today: "2026-01-01"))
        XCTAssertTrue(result.valid)
        XCTAssertEqual(result.documentNumber, Fixture.passportNumber)
        XCTAssertEqual(result.birthDate, "1974-08-12")
        XCTAssertEqual(result.expiryDate, "2012-04-15")
        XCTAssertEqual(result.givenNames, "ANNA MARIA")
        let tampered = try XCTUnwrap(parseMrz(text: Fixture.mrz.replacingOccurrences(of: "L898902C3", with: "L898902C4"), today: "2026-01-01"))
        XCTAssertFalse(tampered.valid)
    }

    func testSuggestionsFlagUnverifiedValues() {
        let s = suggestFields(documentType: .passport, ocrText: Fixture.mrz, today: "2026-01-01")
        XCTAssertEqual(s.first { $0.key == "document_number" }?.verified, true)
        XCTAssertEqual(s.first { $0.key == "surname" }?.verified, false)
    }

    func testExpiryStatusBoundaries() {
        XCTAssertEqual(expiryStatus(expiry: nil, today: "2026-01-01", warningDays: 30), .noExpiry)
        XCTAssertEqual(expiryStatus(expiry: "2026-01-01", today: "2026-01-01", warningDays: 30), .expiringSoon(daysRemaining: 0))
        XCTAssertEqual(expiryStatus(expiry: "2025-12-31", today: "2026-01-01", warningDays: 30), .expired(daysAgo: 1))
        XCTAssertEqual(expiryStatus(expiry: "2026-02-01", today: "2026-01-01", warningDays: 30), .valid(daysRemaining: 31))
        XCTAssertEqual(expiryDateFromValue(kind: .monthYear, value: "02/28"), "2028-02-29")
        XCTAssertEqual(reminderDate(expiry: "2026-03-01", daysBefore: 30, today: "2026-01-01"), "2026-01-30")
    }

    func testWalletDtoRoundTrip() throws {
        let wallet = WalletDto(
            schemaVersion: walletSchemaVersion(), people: [PersonDto(id: "p", displayName: "Sam", notes: nil, aliases: [])],
            documents: [])
        let json = try encodeWallet(wallet: wallet)
        XCTAssertEqual(try decodeWallet(json: json), wallet)
        // An older wallet is written back as the current schema (its documents are upgraded when read).
        var old = wallet
        old.schemaVersion = 1
        XCTAssertEqual(try decodeWallet(json: encodeWallet(wallet: old)).schemaVersion, walletSchemaVersion())
        XCTAssertThrowsError(try decodeWallet(json: #"{"schema_version":99,"people":[],"documents":[]}"#))
    }

    func testISODay() {
        let date = ISODay.date(from: "2030-07-04")!
        XCTAssertEqual(ISODay.string(from: date), "2030-07-04")
        XCTAssertNil(ISODay.date(from: "garbage"))
    }

    /// The date field shows a picker as soon as this parses, so half-typed and impossible dates must not.
    func testISODayOnlyAcceptsCompleteRealDates() {
        for typed in ["2030-12-2", "2030-12-0", "2030-02-31", "2030-13-01", "25-12-2030", "2030-1-05", "2030--1-5", " 2030-07-04"] {
            XCTAssertNil(ISODay.date(from: typed), typed)
        }
        XCTAssertNotNil(ISODay.date(from: "2028-02-29"))
        // Other typed forms become a real date once the core has normalized them.
        XCTAssertNotNil(ISODay.date(from: normalizeField(kind: .date, value: "2030-12-2")))
        XCTAssertNotNil(ISODay.date(from: normalizeField(kind: .date, value: "25.12.2030")))
    }

    func testTripValidityComesFromRust() {
        XCTAssertEqual(tripValidity(documentType: .passport, expiry: "2026-05-31", tripDate: "2026-06-01"), .expiredBeforeTrip)
        if case .shortValidity = tripValidity(documentType: .passport, expiry: "2026-09-01", tripDate: "2026-06-01") {} else {
            XCTFail("a passport with three months left is short for most borders")
        }
        if case .valid = tripValidity(documentType: .drivingLicence, expiry: "2026-09-01", tripDate: "2026-06-01") {} else {
            XCTFail("the six-month rule is about passports")
        }
    }
}
