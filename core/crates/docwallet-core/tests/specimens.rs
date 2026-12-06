//! Field suggestions from the OCR text of real document specimens (see `fixtures/specimens/SOURCES.md`).
//!
//! Each case lists every field the scan should fill (the MRZ line itself aside), so a wrong suggestion
//! fails as surely as a missing one. Fields a case doesn't list are ones the specimen leaves blank or that
//! the parser can't read yet; those are noted per case.

use docwallet_core::{detect_document_type, suggest_fields, Date, DocumentType};

fn check(file: &str, text: &str, document_type: DocumentType, expected: &[(&str, &str)]) {
    let today = Date::parse_iso("2026-12-02").unwrap();
    let mut got: Vec<(String, String)> = suggest_fields(document_type, text, today)
        .into_iter()
        .filter(|s| s.key != "mrz")
        .map(|s| (s.key, s.value))
        .collect();
    got.sort();
    let mut want: Vec<(String, String)> = expected
        .iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
    want.sort();
    assert_eq!(got, want, "{file}");
}

macro_rules! specimen {
    ($name:ident, $file:literal, $type:expr, [$(($k:literal, $v:literal)),* $(,)?]) => {
        #[test]
        fn $name() {
            check($file, include_str!(concat!("fixtures/specimens/", $file)), $type, &[$(($k, $v)),*]);
        }
    };
}

use DocumentType::*;

// EU

specimen!(
    eu_passport,
    "eu-passport.txt",
    Passport,
    [
        ("surname", "DE BRUIJN"),
        ("given_names", "WILLEKE LISELOTTE"),
        ("document_number", "SPECI2014"),
        ("nationality", "NLD"),
        ("issuing_country", "NLD"),
        ("date_of_birth", "1965-03-10"),
        ("sex", "F"),
        ("issue_date", "2014-03-09"),
        ("expiry_date", "2024-03-09"),
        ("personal_number", "999999990"),
    ]
);

specimen!(
    eu_national_id,
    "eu-national_id.txt",
    NationalId,
    [
        ("surname", "De Bruijn"),
        ("given_names", "Willeke Liselotte"),
        ("document_number", "SPECI2014"),
        ("sex", "F"),
        ("date_of_birth", "1965-03-10"),
        ("issue_date", "2014-03-09"),
        ("expiry_date", "2024-03-09"),
    ]
);

// A blank sticker: nothing to fill, and nothing made up from its repeating background text.
specimen!(eu_visa, "eu-visa.txt", Visa, []);

// Not read yet: OCR turns the Greek field tags (4α, 4β) and Greek names into Latin letters.
specimen!(eu_driving, "eu-driving.txt", DrivingLicence, []);

specimen!(
    eu_insurance_de,
    "eu-insurance_de.txt",
    InsuranceCard,
    [
        ("insured_name", "ERIKA MUSTERMANN"),
        ("insurer", "AOK MUSTER"),
        ("member_number", "A123456789"),
        ("date_of_birth", "1964-08-12"),
        ("expiry_date", "2014-10-31"),
    ]
);

specimen!(
    eu_insurance_fr,
    "eu-insurance_fr.txt",
    InsuranceCard,
    [
        ("insured_name", "JULIETTE DURAND"),
        ("insurer", "CPAM XXXXXXXX"),
        ("member_number", "245127503305723"),
        ("date_of_birth", "1945-12-05"),
        ("expiry_date", "2020-07-07"),
    ]
);

// China

specimen!(
    cn_passport,
    "cn-passport.txt",
    Passport,
    [
        ("surname", "ZHENGJIAN"),
        ("given_names", "YANGBEN"),
        ("document_number", "E90000082"),
        ("nationality", "CHN"),
        ("issuing_country", "CHN"),
        ("date_of_birth", "1981-08-03"),
        ("sex", "F"),
        ("issue_date", "2011-10-19"),
        ("expiry_date", "2021-10-18"),
        ("place_of_birth", "BEIJING"),
        ("place_of_issue", "SHANDONG"),
        // The MRZ's optional data field, which Chinese passports fill with a check code.
        ("personal_number", "NGKELMPONBPJB9"),
    ]
);

// The sample prints placeholders (YYYYMMDD) instead of a number and dates.
specimen!(
    cn_national_id,
    "cn-national_id.txt",
    NationalId,
    [("surname", "某"), ("given_names", "某某"),]
);

// The side without personal data.
specimen!(cn_residence, "cn-residence.txt", ResidencePermit, []);

// Not read yet: the visa number (no label) and the issuing place (no field). The passport number is masked.
specimen!(
    cn_visa,
    "cn-visa.txt",
    Visa,
    [
        ("visa_type", "L"),
        ("entries", "M"),
        ("issue_date", "2011-12-09"),
        ("expiry_date", "2012-12-09"),
    ]
);

// A sample with placeholders ("19**-**-**", "男/女"): no name may be taken from its labels.
specimen!(cn_driving, "cn-driving.txt", DrivingLicence, []);

// The same sample with a resident ID number as its licence number (证号): still a driving licence, and the
// number, with the birth date it encodes, is filled in (licences have no sex field).
#[test]
fn cn_driving_with_resident_id() {
    let text = include_str!("fixtures/specimens/cn-driving.txt").replace(
        "证号 中华人民共和国居民身份证号码（或有效外籍证件号码）",
        "证号 11010519491231002X",
    );
    let today = Date::parse_iso("2026-12-02").unwrap();
    let detected = detect_document_type(&text, today).map(|d| d.document_type);
    assert_eq!(detected, Some(DrivingLicence));
    check(
        "cn-driving.txt (with number)",
        &text,
        DrivingLicence,
        &[
            ("document_number", "11010519491231002X"),
            ("date_of_birth", "1949-12-31"),
        ],
    );
}

// Not read yet: the sample's card number fails its check digit and OCR splits the expiry ("1 2/14").
specimen!(cn_bank, "cn-bank.txt", BankCard, []);

// A blank card: name and number fields are empty.
specimen!(cn_insurance, "cn-insurance.txt", InsuranceCard, []);

// A blank form.
specimen!(cn_birth, "cn-birth.txt", BirthCertificate, []);

// United Arab Emirates

// Personal data blacked out: only the dates are left.
specimen!(
    ae_passport,
    "ae-passport.txt",
    Passport,
    [("issue_date", "2018-06-28"), ("expiry_date", "2023-06-27"),]
);

// The name is printed as one "Name:" line and split on its last word. The expiry date is blank on this
// sample.
specimen!(
    ae_national_id,
    "ae-national_id.txt",
    NationalId,
    [
        ("surname", "Naser"),
        ("given_names", "Hamad Salem"),
        ("document_number", "784-1234-1134567-1"),
        ("sex", "M"),
        ("date_of_birth", "2004-09-29"),
        ("issue_date", "2021-08-08"),
    ]
);

// A 600-pixel image. The one-line name is split with its "Al" family-name particle. Not read: the issue
// date (both OCR passes garble its label, and one misreads the month) and the birth date, which is a year
// only.
specimen!(
    ae_driving,
    "ae-driving.txt",
    DrivingLicence,
    [
        ("surname", "Al Cadi"),
        ("given_names", "Abdullah Ali"),
        ("document_number", "9999999/A"),
        ("expiry_date", "2007-09-26"),
    ]
);

// The type each specimen is detected as. New document types must not take over any of these.
#[test]
fn specimens_detect_as_before() {
    let today = Date::parse_iso("2026-12-02").unwrap();
    let cases = [
        (
            "ae-driving.txt",
            include_str!("fixtures/specimens/ae-driving.txt"),
            Some((DrivingLicence, false)),
        ),
        (
            "ae-national_id.txt",
            include_str!("fixtures/specimens/ae-national_id.txt"),
            Some((NationalId, false)),
        ),
        (
            "ae-passport.txt",
            include_str!("fixtures/specimens/ae-passport.txt"),
            Some((Passport, false)),
        ),
        (
            "cn-bank.txt",
            include_str!("fixtures/specimens/cn-bank.txt"),
            None,
        ),
        (
            "cn-birth.txt",
            include_str!("fixtures/specimens/cn-birth.txt"),
            Some((BirthCertificate, false)),
        ),
        (
            "cn-driving.txt",
            include_str!("fixtures/specimens/cn-driving.txt"),
            Some((DrivingLicence, false)),
        ),
        (
            "cn-insurance.txt",
            include_str!("fixtures/specimens/cn-insurance.txt"),
            None,
        ),
        (
            "cn-national_id.txt",
            include_str!("fixtures/specimens/cn-national_id.txt"),
            Some((NationalId, false)),
        ),
        (
            "cn-passport.txt",
            include_str!("fixtures/specimens/cn-passport.txt"),
            Some((Passport, true)),
        ),
        (
            "cn-residence.txt",
            include_str!("fixtures/specimens/cn-residence.txt"),
            None,
        ),
        (
            "cn-visa.txt",
            include_str!("fixtures/specimens/cn-visa.txt"),
            Some((Visa, false)),
        ),
        (
            "eu-driving.txt",
            include_str!("fixtures/specimens/eu-driving.txt"),
            None,
        ),
        (
            "eu-insurance_de.txt",
            include_str!("fixtures/specimens/eu-insurance_de.txt"),
            Some((InsuranceCard, false)),
        ),
        (
            "eu-insurance_fr.txt",
            include_str!("fixtures/specimens/eu-insurance_fr.txt"),
            Some((InsuranceCard, false)),
        ),
        (
            "eu-national_id.txt",
            include_str!("fixtures/specimens/eu-national_id.txt"),
            Some((NationalId, false)),
        ),
        (
            "eu-passport.txt",
            include_str!("fixtures/specimens/eu-passport.txt"),
            Some((Passport, true)),
        ),
        (
            "eu-visa.txt",
            include_str!("fixtures/specimens/eu-visa.txt"),
            Some((Visa, false)),
        ),
    ];
    for (file, text, expected) in cases {
        let got = detect_document_type(text, today).map(|d| (d.document_type, d.confident));
        assert_eq!(got, expected, "{file}");
    }
}
