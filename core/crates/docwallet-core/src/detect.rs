//! Working out a document's type from OCR text, the order of the manual type list, and where a date picker
//! should open for each date field. Guesses only: the user can always change the type.

use crate::date::Date;
use crate::mrz::parse_mrz;
use crate::suggest::{
    find_card_number, find_cn_resident_id, find_emirates_id, fold_label_text, label_positions,
};
use crate::template::DocumentType;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct TypeDetection {
    pub document_type: DocumentType,
    /// True when a checksum backs the guess (a valid MRZ, a Chinese resident ID number or a Luhn-valid card
    /// number); false for a guess from printed words alone.
    pub confident: bool,
}

/// Words printed on each type, lowercase and unaccented (see `fold_label_text`). Checked in this order, most
/// specific first: a visa or residence permit also names the passport it belongs to, and a driving licence
/// can say "identity". Labels of up to four letters only count as whole words.
const KEYWORDS: [(DocumentType, &[&str]); 8] = [
    (
        DocumentType::MarriageCertificate,
        &[
            "marriage certificate",
            "certificate of marriage",
            "heiratsurkunde",
            "eheurkunde",
            "acte de mariage",
            "certificado de matrimonio",
            "certificato di matrimonio",
            "huwelijksakte",
            "结婚证",
        ],
    ),
    (
        DocumentType::BirthCertificate,
        &[
            "birth certificate",
            "certificate of birth",
            "geburtsurkunde",
            "acte de naissance",
            "certificado de nacimiento",
            "certificato di nascita",
            "geboorteakte",
            "出生医学证明",
            "出生证明",
        ],
    ),
    (
        DocumentType::DrivingLicence,
        &[
            "driving licence",
            "driving license",
            "driver license",
            "driver licence",
            "driver's license",
            "drivers license",
            "fuhrerschein",
            "permis de conduire",
            "permiso de conduccion",
            "permiso de conducir",
            "patente di guida",
            "rijbewijs",
            "carta de conducao",
            "驾驶证",
        ],
    ),
    (
        DocumentType::ResidencePermit,
        &[
            "residence permit",
            "residence card",
            "aufenthaltstitel",
            "aufenthaltserlaubnis",
            "titre de sejour",
            "permiso de residencia",
            "permesso di soggiorno",
            "verblijfsvergunning",
            "autorizacao de residencia",
            "居留许可",
            "居留证",
        ],
    ),
    (DocumentType::Visa, &["visa", "visum", "签证"]),
    (
        DocumentType::InsuranceCard,
        &[
            "health insurance",
            "insurance card",
            "european health insurance card",
            "krankenversicherung",
            "versichertenkarte",
            "carte vitale",
            "assurance maladie",
            "tarjeta sanitaria",
            "tessera sanitaria",
            "zorgverzekering",
            "医疗保险",
            "医保",
        ],
    ),
    (
        DocumentType::NationalId,
        &[
            "identity card",
            "national id",
            "personalausweis",
            "carte nationale d'identite",
            "carte d'identite",
            "documento nacional de identidad",
            "carta d'identita",
            "identiteitskaart",
            "cartao de cidadao",
            "居民身份证",
        ],
    ),
    (
        DocumentType::Passport,
        &[
            "passport",
            "reisepass",
            "passeport",
            "pasaporte",
            "passaporto",
            "paspoort",
            "护照",
        ],
    ),
];

/// Words on travel visas that payment cards don't carry. "Visa" alone is also a card network's logo, so a
/// "visa" beside a card number is a bank card unless one of these is printed too.
const TRAVEL_VISA_WORDS: &[&str] = &[
    "schengen",
    "entries",
    "type of visa",
    "visa type",
    "duration of stay",
    "valid for",
    "passport",
    "入境次数",
    "签证类型",
];

/// The most likely type of the document in `ocr_text`, or `None` when nothing points to one.
///
/// An MRZ wins, then numbers with check digits (Chinese resident ID, Emirates ID, a Luhn-valid card number),
/// then printed words. The MRZ document code tells passports (`P`), visas (`V`) and residence permits (`AR`,
/// `IR`, `RP`, …) from other identity cards.
pub fn detect_document_type(ocr_text: &str, today: Date) -> Option<TypeDetection> {
    if let Some(m) = parse_mrz(ocr_text, today) {
        return Some(TypeDetection {
            document_type: mrz_type(&m.document_code),
            confident: m.valid,
        });
    }
    let confident = |document_type| {
        Some(TypeDetection {
            document_type,
            confident: true,
        })
    };
    let folded: Vec<String> = ocr_text.lines().map(fold_label_text).collect();
    let mentions = |words: &[&str]| {
        folded
            .iter()
            .any(|line| words.iter().any(|w| label_positions(line, w).next().is_some()))
    };
    if find_cn_resident_id(ocr_text, today).is_some() {
        // A Chinese driving licence's number is the holder's resident ID number, so the printed title decides.
        return confident(if mentions(keywords(DocumentType::DrivingLicence)) {
            DocumentType::DrivingLicence
        } else {
            DocumentType::NationalId
        });
    }
    if let Some((_, true)) = find_emirates_id(ocr_text) {
        return confident(DocumentType::NationalId);
    }
    // Printed words come before a card number: insurance cards and licences carry long numbers too, and an
    // insurance number can pass Luhn by chance.
    if let Some((document_type, _)) = KEYWORDS.iter().find(|(_, words)| mentions(words)) {
        if *document_type == DocumentType::Visa
            && !mentions(TRAVEL_VISA_WORDS)
            && find_card_number(ocr_text).is_some()
        {
            return confident(DocumentType::BankCard);
        }
        return Some(TypeDetection {
            document_type: *document_type,
            confident: false,
        });
    }
    if find_card_number(ocr_text).is_some() {
        return confident(DocumentType::BankCard);
    }
    None
}

/// The printed words for `document_type` from `KEYWORDS`.
fn keywords(document_type: DocumentType) -> &'static [&'static str] {
    KEYWORDS
        .iter()
        .find(|(t, _)| *t == document_type)
        .map_or(&[], |(_, words)| words)
}

/// Type for an MRZ document code ("P<", "PD", "V<", "ID", "IR", "AR"…).
fn mrz_type(code: &str) -> DocumentType {
    let code = code.trim_end_matches('<');
    match code.chars().next() {
        Some('P') => DocumentType::Passport,
        Some('V') => DocumentType::Visa,
        _ if matches!(code, "AR" | "IR" | "RP" | "RT" | "RE" | "CR") || code.starts_with('R') => {
            DocumentType::ResidencePermit
        }
        _ => DocumentType::NationalId,
    }
}

impl DocumentType {
    /// The types most people add, shown first in the manual type list.
    pub const COMMON: [DocumentType; 5] = [
        DocumentType::Passport,
        DocumentType::NationalId,
        DocumentType::DrivingLicence,
        DocumentType::BankCard,
        DocumentType::ResidencePermit,
    ];
}

/// Where a date picker opens for a field, and the days it allows. `None` bounds are open.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct DateFieldHint {
    pub initial: Date,
    pub earliest: Option<Date>,
    pub latest: Option<Date>,
}

/// A sensible starting day for an empty date field: a birth date in the past (an adult's), an issue date
/// today, an expiry date years ahead (part way through a typical validity). Expiry dates have no bounds, since
/// expired documents are kept too. Past-only fields can't be after today. A visa's "valid from" may be in
/// the future.
pub fn date_field_hint(document_type: DocumentType, key: &str, today: Date) -> DateFieldHint {
    use DocumentType::*;
    let years = |n: i32| today.add_months(n * 12);
    let past = |initial| DateFieldHint {
        initial,
        earliest: Some(Date::new(1900, 1, 1).expect("valid date")),
        latest: Some(today),
    };
    let open = |initial| DateFieldHint {
        initial,
        earliest: None,
        latest: None,
    };
    match key {
        "date_of_birth" => past(years(-30)),
        "marriage_date" => past(years(-5)),
        "issue_date" if document_type == Visa => open(today),
        "issue_date" => past(today),
        "expiry_date" => open(match document_type {
            Passport | NationalId | DrivingLicence => years(5),
            ResidencePermit => years(2),
            Visa => today.add_months(6),
            _ => years(1),
        }),
        _ => open(today),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn today() -> Date {
        Date::new(2026, 6, 1).unwrap()
    }

    fn detect(text: &str) -> Option<(DocumentType, bool)> {
        detect_document_type(text, today()).map(|d| (d.document_type, d.confident))
    }

    const TD3: &str =
        "P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<<<<\nL898902C36UTO7408122F1204159ZE184226B<<<<<10";

    #[test]
    fn passport_from_mrz() {
        assert_eq!(detect(TD3), Some((DocumentType::Passport, true)));
    }

    #[test]
    fn mrz_codes() {
        assert_eq!(mrz_type("P<"), DocumentType::Passport);
        assert_eq!(mrz_type("PD"), DocumentType::Passport);
        assert_eq!(mrz_type("V<"), DocumentType::Visa);
        assert_eq!(mrz_type("ID"), DocumentType::NationalId);
        assert_eq!(mrz_type("I<"), DocumentType::NationalId);
        assert_eq!(mrz_type("IR"), DocumentType::ResidencePermit);
        assert_eq!(mrz_type("AR"), DocumentType::ResidencePermit);
        assert_eq!(mrz_type("RP"), DocumentType::ResidencePermit);
        assert_eq!(mrz_type("AC"), DocumentType::NationalId);
    }

    #[test]
    fn td1_identity_card() {
        let text =
            "I<UTOD231458907<<<<<<<<<<<<<<<\n7408122F1204159UTO<<<<<<<<<<<6\nERIKSSON<<ANNA<MARIA<<<<<<<<<<";
        assert_eq!(detect(text), Some((DocumentType::NationalId, true)));
    }

    #[test]
    fn mrz_wins_over_words() {
        // A passport's data page also prints "Passport No" beside other labels.
        let text = format!("PASSPORT / REISEPASS\nResidence permit holder\n{TD3}");
        assert_eq!(detect(&text).map(|d| d.0), Some(DocumentType::Passport));
    }

    #[test]
    fn chinese_resident_id() {
        let text = "姓名 张三\n公民身份号码 11010519491231002X";
        assert_eq!(detect(text), Some((DocumentType::NationalId, true)));
    }

    #[test]
    fn chinese_driving_licence_with_resident_id() {
        // The licence number (证号) is the holder's resident ID number.
        let text = "中华人民共和国机动车驾驶证\n证号 11010519491231002X\n姓名 张三";
        assert_eq!(detect(text), Some((DocumentType::DrivingLicence, true)));
        // The specimen with its placeholder replaced by a real-looking number. It also prints
        // "居民身份证号码" as the number's caption, which must not make it an identity card.
        let specimen = include_str!("../tests/fixtures/specimens/cn-driving.txt").replace(
            "证号 中华人民共和国居民身份证号码（或有效外籍证件号码）",
            "证号 11010519491231002X",
        );
        assert_eq!(detect(&specimen), Some((DocumentType::DrivingLicence, true)));
        let with_caption = include_str!("../tests/fixtures/specimens/cn-driving.txt")
            .replace("（或有效外籍证件号码）", " 11010519491231002X");
        assert_eq!(detect(&with_caption), Some((DocumentType::DrivingLicence, true)));
    }

    #[test]
    fn bank_card_from_luhn_number() {
        assert_eq!(
            detect("EXAMPLE BANK\n4111 1111 1111 1111\nVALID THRU 08/29"),
            Some((DocumentType::BankCard, true))
        );
        // A number that fails Luhn is not a card.
        assert_eq!(detect("4111 1111 1111 1112"), None);
    }

    #[test]
    fn words_in_several_languages() {
        let cases = [
            ("DRIVING LICENCE\n1. SAMPLE", DocumentType::DrivingLicence),
            ("FÜHRERSCHEIN", DocumentType::DrivingLicence),
            ("Fuhrerschein", DocumentType::DrivingLicence),
            ("PERMIS DE CONDUIRE", DocumentType::DrivingLicence),
            ("中华人民共和国机动车驾驶证", DocumentType::DrivingLicence),
            ("RESIDENCE PERMIT", DocumentType::ResidencePermit),
            ("Titre de séjour", DocumentType::ResidencePermit),
            ("SCHENGEN VISA\nPassport No X123", DocumentType::Visa),
            ("European Health Insurance Card", DocumentType::InsuranceCard),
            ("Carte d'identité", DocumentType::NationalId),
            ("PERSONALAUSWEIS", DocumentType::NationalId),
            ("居民身份证", DocumentType::NationalId),
            ("UNITED KINGDOM PASSPORT", DocumentType::Passport),
            ("中华人民共和国护照", DocumentType::Passport),
            ("CERTIFICATE OF BIRTH", DocumentType::BirthCertificate),
            ("Marriage Certificate", DocumentType::MarriageCertificate),
            ("结婚证", DocumentType::MarriageCertificate),
        ];
        for (text, expected) in cases {
            assert_eq!(detect(text), Some((expected, false)), "{text}");
        }
    }

    #[test]
    fn words_beat_card_numbers() {
        // An insurance number that happens to pass Luhn doesn't make the card a bank card.
        assert_eq!(
            detect("HEALTH INSURANCE\n4111 1111 1111 1111").map(|d| d.0),
            Some(DocumentType::InsuranceCard)
        );
    }

    #[test]
    fn visa_branded_card_is_a_bank_card() {
        assert_eq!(
            detect("EXAMPLE BANK\n4111 1111 1111 1111\nVALID THRU 08/29\nVISA"),
            Some((DocumentType::BankCard, true))
        );
        assert_eq!(
            detect("VISA DEBIT\n4111-1111-1111-1111"),
            Some((DocumentType::BankCard, true))
        );
        // A travel visa whose number happens to pass Luhn stays a visa.
        assert_eq!(
            detect("SCHENGEN VISA\nNumber of entries MULT\n4111 1111 1111 1111").map(|d| d.0),
            Some(DocumentType::Visa)
        );
        // Without a card number "visa" still means a travel visa.
        assert_eq!(detect("VISA\nType C"), Some((DocumentType::Visa, false)));
    }

    #[test]
    fn short_words_stand_alone() {
        // "visa" inside another word, and "date of birth" on any ID, say nothing about the type.
        assert_eq!(detect("Advisable\nDate of birth 01.02.1990"), None);
    }

    #[test]
    fn nothing_recognised() {
        assert_eq!(detect(""), None);
        assert_eq!(detect("Lorem ipsum dolor sit amet"), None);
    }

    #[test]
    fn common_types_are_distinct() {
        let mut seen = DocumentType::COMMON.to_vec();
        seen.dedup();
        assert_eq!(seen.len(), DocumentType::COMMON.len());
        assert!(!DocumentType::COMMON.contains(&DocumentType::Other));
    }

    #[test]
    fn date_hints() {
        let t = today();
        let birth = date_field_hint(DocumentType::Passport, "date_of_birth", t);
        assert_eq!(birth.initial, Date::new(1996, 6, 1).unwrap());
        assert_eq!(birth.latest, Some(t));

        let expiry = date_field_hint(DocumentType::Passport, "expiry_date", t);
        assert_eq!(expiry.initial, Date::new(2031, 6, 1).unwrap());
        assert_eq!((expiry.earliest, expiry.latest), (None, None));
        assert!(date_field_hint(DocumentType::Visa, "expiry_date", t).initial > t);

        let issue = date_field_hint(DocumentType::DrivingLicence, "issue_date", t);
        assert_eq!((issue.initial, issue.latest), (t, Some(t)));
        // A visa can be valid from a day still to come.
        assert_eq!(date_field_hint(DocumentType::Visa, "issue_date", t).latest, None);

        let marriage = date_field_hint(DocumentType::MarriageCertificate, "marriage_date", t);
        assert!(marriage.initial < t && marriage.latest == Some(t));
        assert_eq!(date_field_hint(DocumentType::Other, "custom", t).initial, t);
    }
}
