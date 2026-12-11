import DocWalletCore
import UIKit
import XCTest

@testable import DocWallet

/// Builds machine-readable zones with correct ICAO 9303 check digits, so documents can be rendered in the
/// conventions of many countries without copying anybody's real one. Names are the "specimen" names the
/// issuing countries print on their own samples, or plain placeholders; every number is made up.
enum MRZSpecimen {
    static func checkDigit(_ field: String) -> String {
        let weights = [7, 3, 1]
        let sum = field.unicodeScalars.enumerated().reduce(0) { sum, item in
            let c = item.element
            let value = c == "<" ? 0 : (48...57).contains(c.value) ? Int(c.value) - 48 : Int(c.value) - 55
            return sum + value * weights[item.offset % 3]
        }
        return String(sum % 10)
    }

    private static func pad(_ s: String, _ length: Int) -> String { s.padding(toLength: length, withPad: "<", startingAt: 0) }
    private static func name(_ surname: String, _ given: String) -> String {
        surname.replacingOccurrences(of: " ", with: "<") + "<<" + given.replacingOccurrences(of: " ", with: "<")
    }

    /// Passport (TD3): two lines of 44. `birth`/`expiry` are YYMMDD.
    static func passport(
        code: String = "P", country: String, surname: String, given: String, number: String, nationality: String? = nil,
        birth: String, sex: String, expiry: String, personal: String = ""
    ) -> [String] {
        let number = pad(number, 9)
        let personalField = pad(personal, 14)
        let personalCheck = personal.isEmpty ? "<" : checkDigit(personalField)
        let start = number + checkDigit(number)
        let dates = birth + checkDigit(birth)
        let tail = expiry + checkDigit(expiry) + personalField + personalCheck
        let line2 = start + pad(nationality ?? country, 3) + dates + sex + tail
        return [pad(pad(code, 2) + pad(country, 3) + name(surname, given), 44), line2 + checkDigit(start + dates + tail)]
    }

    /// ID card (TD1): three lines of 30. Numbers longer than nine characters continue in the optional field,
    /// as on Belgian and Portuguese cards.
    static func card(
        code: String, country: String, surname: String, given: String, number: String, nationality: String? = nil,
        birth: String, sex: String, expiry: String
    ) -> [String] {
        let head: String
        if number.count > 9 {
            head = String(number.prefix(9)) + "<" + pad(String(number.dropFirst(9)) + checkDigit(number), 15)
        } else {
            head = pad(number, 9) + checkDigit(pad(number, 9)) + pad("", 15)
        }
        let line1 = pad(code, 2) + pad(country, 3) + head
        let dates = birth + checkDigit(birth) + sex + expiry + checkDigit(expiry)
        let line2 = dates + pad(nationality ?? country, 3) + pad("", 11)
        let composite = checkDigit(head + birth + checkDigit(birth) + expiry + checkDigit(expiry) + pad("", 11))
        return [line1, line2 + composite, pad(name(surname, given), 30)]
    }
}

/// The same scan step as `DocumentScanTests`, on documents laid out the way different countries issue them.
final class CountryDocumentScanTests: XCTestCase {
    private let today: IsoDate = "2026-01-01"

    private func suggestions(_ rows: [SyntheticPage.Row], as type: DocumentType) async -> [String: FieldSuggestion] {
        let texts = await OCRService.recognizeText(in: [SyntheticPage(rows: rows).imageAttachment], today: today)
        let result = OCRService.suggestions(texts: texts, for: type, today: today)
        return Dictionary(result.suggestions.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func describe(_ s: [String: FieldSuggestion]) -> String {
        s.values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)\($0.verified ? " ✓" : "")" }.joined(separator: ", ")
    }

    // MARK: Passports

    private struct Passport {
        var country: String
        var code = "P"
        var surname: String
        var given: String
        var number: String
        var personal = ""
        /// What the country field reads as once fillers are dropped (Germany's code is the single letter D).
        var expectedCountry: String { country }
    }

    private static let passports = [
        Passport(country: "D", surname: "MUSTERMANN", given: "ERIKA", number: "C01X00T47"),
        Passport(country: "CHN", code: "PO", surname: "ZHENGJIAN", given: "YANGBEN", number: "E12345678"),
        Passport(country: "USA", surname: "TRAVELER", given: "HAPPY", number: "340020013"),
        Passport(country: "GBR", surname: "UK SPECIMEN", given: "ANGELA ZOE", number: "925665416"),
        Passport(country: "FRA", surname: "SPECIMEN", given: "NATACHA", number: "14AA00002"),
        Passport(country: "NLD", surname: "DE BRUIJN", given: "WILLEKE LISELOTTE", number: "SPECI2014", personal: "999999990"),
        Passport(country: "JPN", surname: "GAIMU", given: "SAKURA", number: "TK1234567"),
        Passport(country: "IND", surname: "SPECIMEN", given: "ASHA", number: "J8369854"),
        Passport(country: "ARE", surname: "SAMPLE", given: "SAM", number: "A1234567"),
        Passport(country: "BRA", surname: "DA SILVA SPECIMEN", given: "MARIA", number: "FN123456"),
        Passport(country: "KOR", surname: "HONG", given: "GILDONG", number: "M12345678"),
        Passport(country: "AUS", surname: "CITIZEN", given: "JANE", number: "PA1234567"),
    ]

    /// Passports share one layout worldwide; what differs is the country code (one to three letters), the
    /// document code, how long the number is, compound surnames and whether a personal number is printed.
    func testPassportsOfDifferentCountries() async {
        for passport in Self.passports {
            let lines = MRZSpecimen.passport(
                code: passport.code, country: passport.country, surname: passport.surname, given: passport.given,
                number: passport.number, birth: "740812", sex: "F", expiry: "310415", personal: passport.personal)
            XCTAssertEqual(lines.map(\.count), [44, 44], passport.country)
            let s = await suggestions([.text("PASSPORT"), .text("")] + lines.map(SyntheticPage.Row.mrz), as: .passport)
            let context = "\(passport.country): \(describe(s))"
            XCTAssertEqual(s["document_number"]?.value, passport.number, context)
            XCTAssertEqual(s["document_number"]?.verified, true, context)
            XCTAssertEqual(s["issuing_country"]?.value, passport.country, context)
            XCTAssertEqual(s["nationality"]?.value, passport.country, context)
            XCTAssertEqual(s["surname"]?.value, passport.surname, context)
            XCTAssertEqual(s["given_names"]?.value, passport.given, context)
            XCTAssertEqual(s["date_of_birth"]?.value, "1974-08-12", context)
            XCTAssertEqual(s["expiry_date"]?.value, "2031-04-15", context)
            XCTAssertEqual(s["mrz"]?.verified, true, context)
            if !passport.personal.isEmpty { XCTAssertEqual(s["personal_number"]?.value, passport.personal, context) }
        }
    }

    // MARK: Identity cards

    func testIdentityCardsOfDifferentCountries() async {
        let cards: [(code: String, country: String, surname: String, given: String, number: String)] = [
            ("ID", "D", "MUSTERMANN", "ERIKA", "T22000129"),
            ("I", "NLD", "VAN DER BERG", "WILLEKE", "SPECI2014"),
            ("ID", "FRA", "MARTIN", "MAELYS GAELLE", "X4RTBPFW4"),
            ("ID", "ESP", "ESPANOLA ESPANOLA", "CARMEN", "CAA000000"),
            ("ID", "ITA", "ROSSI", "BIANCA", "CA00000AA"),
            ("ID", "SWE", "SVENSSON", "SVEN", "59000002"),
            // Twelve characters: the number runs on into the optional field (Belgium, Portugal).
            ("ID", "BEL", "SPECIMEN", "SPECIMEN", "592012345678"),
            ("ID", "PRT", "SILVA", "ANA", "112345678ZZ4"),
        ]
        for card in cards {
            let lines = MRZSpecimen.card(
                code: card.code, country: card.country, surname: card.surname, given: card.given, number: card.number,
                birth: "740812", sex: "F", expiry: "310415")
            XCTAssertEqual(lines.map(\.count), [30, 30, 30], card.country)
            let s = await suggestions(lines.map(SyntheticPage.Row.mrz), as: .nationalId)
            let context = "\(card.country): \(describe(s))"
            XCTAssertEqual(s["document_number"]?.value, card.number, context)
            XCTAssertEqual(s["document_number"]?.verified, true, context)
            XCTAssertEqual(s["nationality"]?.value, card.country, context)
            XCTAssertEqual(s["surname"]?.value, card.surname, context)
            XCTAssertEqual(s["given_names"]?.value, card.given, context)
            XCTAssertEqual(s["expiry_date"]?.value, "2031-04-15", context)
            XCTAssertEqual(s["mrz"]?.verified, true, context)
        }
    }

    // MARK: Driving licences

    /// EU/EEA and UK licences print field numbers, not words.
    func testEuropeanDrivingLicence() async {
        let s = await suggestions(
            [.text("FÜHRERSCHEIN   BUNDESREPUBLIK DEUTSCHLAND", size: 28), .text("1.  MUSTERMANN"), .text("2.  ERIKA"),
             .text("3.  12.08.1964  BERLIN"), .text("4a. 22.01.2014      4c. LANDRATSAMT MUSTERSTADT"), .text("4b. 21.01.2029"),
             .text("5.  B472RRE2155"), .text("9.  B")],
            as: .drivingLicence)
        let context = describe(s)
        XCTAssertEqual(s["date_of_birth"]?.value, "1964-08-12", context)
        XCTAssertEqual(s["issue_date"]?.value, "2014-01-22", context)
        XCTAssertEqual(s["expiry_date"]?.value, "2029-01-21", context)
        XCTAssertEqual(s["document_number"]?.value, "B472RRE2155", context)
        XCTAssertTrue(s.values.allSatisfy { !$0.verified }, context)
    }

    func testBritishDrivingLicence() async {
        let s = await suggestions(
            [.text("DRIVING LICENCE   UK", size: 28), .text("1.  MORGAN"), .text("2.  SARAH MEREDYTH"), .text("3.  11.03.1976  UNITED KINGDOM"),
             .text("4a. 19.01.2023   4c. DVLA"), .text("4b. 18.01.2033"), .text("5.  MORGA753116SM9IJ 35"), .text("8.  122 BURNS CRESCENT, EDINBURGH")],
            as: .drivingLicence)
        let context = describe(s)
        XCTAssertEqual(s["date_of_birth"]?.value, "1976-03-11", context)
        XCTAssertEqual(s["issue_date"]?.value, "2023-01-19", context)
        XCTAssertEqual(s["expiry_date"]?.value, "2033-01-18", context)
        XCTAssertEqual(s["document_number"]?.value, "MORGA753116SM9IJ", context)
    }

    /// US licences abbreviate the labels and put the month first.
    func testAmericanDrivingLicence() async {
        let s = await suggestions(
            [.text("UTOPIA STATE   DRIVER LICENSE", size: 28), .labelled("DL", "S1234567"), .labelled("EXP", "08/31/2029"),
             .text("SAMPLE"), .text("SAM"), .text("123 MAIN STREET, ANYTOWN"), .labelled("DOB", "08/31/1990"), .labelled("ISS", "09/15/2021")],
            as: .drivingLicence)
        let context = describe(s)
        XCTAssertEqual(s["date_of_birth"]?.value, "1990-08-31", context)
        XCTAssertEqual(s["expiry_date"]?.value, "2029-08-31", context)
        XCTAssertEqual(s["issue_date"]?.value, "2021-09-15", context)
    }

    // MARK: Labels in other languages

    func testLabelledDatesInSeveralLanguages() async {
        let pages: [(language: String, rows: [SyntheticPage.Row])] = [
            ("German", [.text("KRANKENVERSICHERUNG"), .labelled("Geburtsdatum", "12.08.1964"), .labelled("Gültig bis", "31.12.2027")]),
            ("French", [.text("ASSURANCE MALADIE"), .labelled("Date de naissance", "12/08/1964"), .labelled("Date d'expiration", "31/12/2027")]),
            ("Spanish", [.text("SEGURO DE SALUD"), .labelled("Fecha de nacimiento", "12-08-1964"), .labelled("Válido hasta", "31-12-2027")]),
            ("Italian", [.text("TESSERA SANITARIA"), .labelled("Data di nascita", "12.08.1964"), .labelled("Scadenza", "31.12.2027")]),
            ("Dutch", [.text("ZORGVERZEKERING"), .labelled("Geboortedatum", "12-08-1964"), .labelled("Geldig tot", "31-12-2027")]),
            ("Portuguese", [.text("SEGURO DE SAUDE"), .labelled("Data de nascimento", "12/08/1964"), .labelled("Data de validade", "31/12/2027")]),
        ]
        for page in pages {
            let s = await suggestions(page.rows, as: .insuranceCard)
            let context = "\(page.language): \(describe(s))"
            XCTAssertEqual(s["date_of_birth"]?.value, "1964-08-12", context)
            XCTAssertEqual(s["expiry_date"]?.value, "2027-12-31", context)
        }
    }

    // MARK: Bank cards

    /// Card networks group their digits differently, and IBANs differ in length by country.
    func testBankCardsOfDifferentNetworksAndCountries() async {
        let cards: [(name: String, printed: String, number: String)] = [
            ("16 digits in fours", "5555 5555 5555 4444", "5555555555554444"),
            ("15 digits, 4-6-5", "3782 822463 10005", "378282246310005"),
            ("19 digits", "6212 3456 7890 1234 569", "6212345678901234569"),
            ("14 digits, 4-6-4", "3056 930902 5904", "30569309025904"),
        ]
        for card in cards {
            XCTAssertNil(validateField(kind: .cardNumber, value: card.number), "\(card.name) must be a valid test number")
            let s = await suggestions([.text("SYNTHETIC BANK"), .text(card.printed, size: 46), .labelled("VALID THRU", "07/31")], as: .bankCard)
            let context = "\(card.name): \(describe(s))"
            XCTAssertEqual(s["card_number"]?.value, card.number, context)
            XCTAssertEqual(s["card_number"]?.verified, true, context)
            XCTAssertEqual(s["card_expiry"]?.value, "07/31", context)
        }

        let ibans = [
            "DE89 3704 0044 0532 0130 00", "GB82 WEST 1234 5698 7654 32", "FR76 3000 6000 0112 3456 7890 189",
            "NL91 ABNA 0417 1643 00", "ES91 2100 0418 4502 0005 1332", "IT60 X054 2811 1010 0000 0123 456",
            "CH93 0076 2011 6238 5295 7", "AE07 0331 2345 6789 0123 456",
        ]
        for printed in ibans {
            let iban = printed.replacingOccurrences(of: " ", with: "")
            XCTAssertNil(validateField(kind: .iban, value: iban), "\(printed) must be a valid example IBAN")
            let s = await suggestions([.text("SYNTHETIC BANK"), .text("IBAN " + printed, size: 30)], as: .bankCard)
            XCTAssertEqual(s["iban"]?.value, iban, "\(printed): \(describe(s))")
            XCTAssertEqual(s["iban"]?.verified, true, printed)
        }
    }
}
