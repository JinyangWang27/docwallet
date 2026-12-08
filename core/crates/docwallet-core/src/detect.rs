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
///
/// The certificates and licences come first: a police clearance names the passport, visa or residence permit
/// it is for, a degree certificate for a foreign student its holder's passport, and a medical licence the
/// "Doctor of Medicine" it rests on. Their words only count as whole words (see `WHOLE_WORD_TYPES`). Arabic
/// "شهادة" alone means any certificate (birth, marriage), so only the names of degrees count.
const KEYWORDS: [(DocumentType, &[&str]); 11] = [
    (
        DocumentType::PoliceClearance,
        &[
            "police clearance",
            "police certificate",
            "certificate of good conduct",
            "good conduct certificate",
            "certificate of no criminal record",
            "no criminal record",
            "criminal record certificate",
            "criminal record check",
            "criminal records check",
            "fuhrungszeugnis",
            "casier judiciaire",
            "antecedentes penales",
            "casellario giudiziale",
            "verklaring omtrent het gedrag",
            "无犯罪记录",
            "حسن سيرة وسلوك",
            "حسن السيرة والسلوك",
            "حسن السيرة و السلوك",
        ],
    ),
    (
        DocumentType::ProfessionalLicence,
        &[
            "licence to practise",
            "licence to practice",
            "license to practice",
            "license to practise",
            "professional licence",
            "professional license",
            "practising certificate",
            "practicing certificate",
            "practising licence",
            "practicing license",
            "medical licence",
            "medical license",
            "nursing licence",
            "nursing license",
            "执业证书",
            "执业证",
            "执业资格证书",
            "ترخيص مزاولة",
            "رخصة مزاولة",
        ],
    ),
    (
        DocumentType::Degree,
        &[
            "bachelor",
            "bachelors",
            "bachelor's",
            "baccalaureate",
            "master of",
            "master in",
            "master's degree",
            "masters degree",
            "master's in",
            "masters in",
            "master's of",
            "masters of",
            "doctor of",
            "doctor in",
            "doctorate",
            "ph.d",
            "phd",
            "academic degree",
            "diploma",
            "degree certificate",
            "graduation certificate",
            "学士",
            "硕士",
            "博士",
            "毕业证书",
            "学位证书",
            "学历证书",
            "学位",
            "بكالوريوس",
            "ماجستير",
            "دكتوراه",
            "دبلوم",
            "دبلومة",
        ],
    ),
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

/// Types whose printed words must stand alone as words, at both ends: "diploma" is not in "diplomatic", nor
/// "master of" in "postmaster of".
const WHOLE_WORD_TYPES: [DocumentType; 3] = [
    DocumentType::PoliceClearance,
    DocumentType::ProfessionalLicence,
    DocumentType::Degree,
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
    // Where `document_type`'s words are first printed, as (row, byte in the row).
    let first_mention = |document_type: DocumentType| -> Option<(usize, usize)> {
        let words = keywords(document_type);
        let whole_word = WHOLE_WORD_TYPES.contains(&document_type);
        folded.iter().enumerate().find_map(|(i, line)| {
            // A title in large type may wrap ("MASTER" above "OF SCIENCE"): a certificate's words may run on
            // into the next row, as long as they start in this one.
            let joined = folded
                .get(i + 1)
                .filter(|_| whole_word)
                .map(|next| format!("{line} {next}"));
            words
                .iter()
                .filter_map(|w| {
                    if let Some(joined) = &joined {
                        word_positions(joined, w).find(|&p| p < line.len())
                    } else if whole_word {
                        word_positions(line, w).next()
                    } else {
                        label_positions(line, w).next()
                    }
                })
                .min()
                .map(|p| (i, p))
        })
    };
    let mentions_type = |document_type: DocumentType| first_mention(document_type).is_some();
    // The other titles, in `KEYWORDS` order: the first type named.
    let other_types = || {
        KEYWORDS
            .iter()
            .map(|(t, _)| *t)
            .filter(|t| !WHOLE_WORD_TYPES.contains(t))
    };
    let other_type = other_types().find(|t| mentions_type(*t));
    // Where the first of the other titles is printed (not the first in `KEYWORDS` order: a passport that
    // names a visa further down is headed by its own title).
    let first_other = other_types().filter_map(first_mention).min();
    // A certificate or licence named no later than the other title: a document's title heads it, so a
    // clearance names the passport or visa it is for below its own title, while a visa or passport that
    // mentions a clearance, a degree or a licence ("A police clearance is required") prints its own title
    // first.
    // Of several, the one printed first (a licence that says a police clearance is needed for renewal);
    // `WHOLE_WORD_TYPES` order breaks ties.
    let certificate = WHOLE_WORD_TYPES
        .into_iter()
        .enumerate()
        .filter_map(|(i, t)| first_mention(t).map(|at| (at, i, t)))
        .min_by_key(|&(at, i, _)| (at, i))
        .filter(|(at, _, _)| first_other.is_none_or(|other| *at <= other))
        .map(|(_, _, t)| t);
    // A title alone: the number's check digits back the number, not the type.
    let titled = |document_type| {
        Some(TypeDetection {
            document_type,
            confident: false,
        })
    };
    if find_cn_resident_id(ocr_text, today).is_some() {
        // A Chinese driving licence's number is the holder's resident ID number, so the printed title decides.
        // Clearance certificates, licences to practise and degree certificates print it too.
        if mentions_type(DocumentType::DrivingLicence) {
            return confident(DocumentType::DrivingLicence);
        }
        return match certificate {
            Some(other) => titled(other),
            None => confident(DocumentType::NationalId),
        };
    }
    if let Some((_, true)) = find_emirates_id(ocr_text) {
        // A UAE good conduct certificate or licence to practise names the holder's Emirates ID.
        return match certificate {
            Some(other) => titled(other),
            None => confident(DocumentType::NationalId),
        };
    }
    // Printed words come before a card number: insurance cards and licences carry long numbers too, and an
    // insurance number can pass Luhn by chance.
    if let Some(document_type) = certificate {
        return titled(document_type);
    }
    if let Some(document_type) = other_type {
        if document_type == DocumentType::Visa
            && !mentions(TRAVEL_VISA_WORDS)
            && find_card_number(ocr_text).is_some()
        {
            return confident(DocumentType::BankCard);
        }
        return titled(document_type);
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

/// Positions where `word` occurs in `line` as a whole word: no letter or digit directly before or after it.
pub(crate) fn word_positions<'a>(line: &'a str, word: &'a str) -> impl Iterator<Item = usize> + 'a {
    line.match_indices(word).map(|(p, _)| p).filter(move |&p| {
        let before = line[..p].chars().next_back();
        let after = line[p + word.len()..].chars().next();
        let latin = |c: char| c.is_ascii_alphanumeric() || (c.is_alphabetic() && (c as u32) < 0x250);
        let arabic = |c: char| ('\u{0600}'..='\u{06FF}').contains(&c) && c.is_alphanumeric();
        // Chinese isn't split into words by spaces, so it never joins. Arabic words take prefixes ("ال", "و":
        // "البكالوريوس") but not a longer stem ("دبلوماسي", diplomatic, is not "دبلوم"); Arabic punctuation
        // ("،", "؛", "؟") ends a word.
        !before.is_some_and(latin) && !after.is_some_and(|c| latin(c) || arabic(c))
    })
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
            // Clearances are usually accepted for 3 to 6 months.
            Visa | PoliceClearance => today.add_months(6),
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
    fn education_and_clearance_words() {
        let cases = [
            (
                "UNIVERSITY OF EXAMPLE\nBachelor of Engineering",
                DocumentType::Degree,
            ),
            ("This is to certify that\nMASTER OF SCIENCE", DocumentType::Degree),
            ("Doctor of Philosophy", DocumentType::Degree),
            ("HIGHER NATIONAL DIPLOMA", DocumentType::Degree),
            ("Bachelor's Degree in Nursing", DocumentType::Degree),
            ("Bachelor’s Degree in Nursing", DocumentType::Degree),
            ("BACHELOR IN BUSINESS ADMINISTRATION", DocumentType::Degree),
            ("Master in Management", DocumentType::Degree),
            ("Master's Degree in Finance", DocumentType::Degree),
            ("MASTERS IN EDUCATION", DocumentType::Degree),
            ("PhD in Physics", DocumentType::Degree),
            ("Ph.D.", DocumentType::Degree),
            // A title in large type wraps onto the next row.
            ("MASTER\nOF SCIENCE", DocumentType::Degree),
            (
                "UNIVERSITY OF EXAMPLE\nDOCTOR\nOF PHILOSOPHY",
                DocumentType::Degree,
            ),
            ("工学学士学位", DocumentType::Degree),
            ("授予硕士学位", DocumentType::Degree),
            ("学位", DocumentType::Degree),
            ("学士学位证书", DocumentType::Degree),
            ("硕士", DocumentType::Degree),
            ("博士学位", DocumentType::Degree),
            ("普通高等学校毕业证书", DocumentType::Degree),
            ("درجة البكالوريوس في الهندسة", DocumentType::Degree),
            ("شهادة الماجستير", DocumentType::Degree),
            ("POLICE CLEARANCE CERTIFICATE", DocumentType::PoliceClearance),
            ("Certificate of Good Conduct", DocumentType::PoliceClearance),
            ("Führungszeugnis", DocumentType::PoliceClearance),
            ("无犯罪记录证明", DocumentType::PoliceClearance),
            ("شهادة حسن سيرة وسلوك", DocumentType::PoliceClearance),
            // Arabic punctuation ends a word.
            ("شهادة حسن السيرة والسلوك،", DocumentType::PoliceClearance),
            ("Licence to practise medicine", DocumentType::ProfessionalLicence),
            (
                "PROFESSIONAL LICENSE\nRegistered Nurse",
                DocumentType::ProfessionalLicence,
            ),
            ("医师执业证书", DocumentType::ProfessionalLicence),
            ("律师执业证", DocumentType::ProfessionalLicence),
            ("ترخيص مزاولة مهنة الطب", DocumentType::ProfessionalLicence),
        ];
        for (text, expected) in cases {
            assert_eq!(detect(text), Some((expected, false)), "{text}");
        }
    }

    #[test]
    fn certificates_win_over_the_documents_they_name() {
        // A clearance for a visa names the passport and the visa.
        let clearance = "POLICE CLEARANCE CERTIFICATE\nPassport No E12345678\nPurpose: Visa application";
        assert_eq!(
            detect(clearance).map(|d| d.0),
            Some(DocumentType::PoliceClearance)
        );
        // A foreign student's degree names their passport.
        let degree = "MASTER OF ENGINEERING\nPassport number X1234567";
        assert_eq!(detect(degree).map(|d| d.0), Some(DocumentType::Degree));
        // A licence that names the clearance its renewal needs.
        let renewal = "MEDICAL LICENCE\nRegistration No 7712345\nA police clearance is required for renewal";
        assert_eq!(
            detect(renewal).map(|d| d.0),
            Some(DocumentType::ProfessionalLicence)
        );
        // A doctor's licence names the degree it rests on.
        let licence = "MEDICAL LICENSE\nDoctor of Medicine\nLicense No MD-123456";
        assert_eq!(
            detect(licence).map(|d| d.0),
            Some(DocumentType::ProfessionalLicence)
        );
    }

    #[test]
    fn documents_mentioning_a_certificate_keep_their_title() {
        // A visa, passport or residence document that mentions a clearance, a degree or a licence below its
        // own title is still that document.
        let cases = [
            (
                "VISA\nType C\nRemarks: A police clearance is required",
                DocumentType::Visa,
            ),
            (
                "SCHENGEN VISA\nPurpose: Master of Science studies",
                DocumentType::Visa,
            ),
            (
                "UNITED KINGDOM PASSPORT\nProfession: Doctor of Medicine",
                DocumentType::Passport,
            ),
            (
                "RESIDENCE PERMIT\nRemarks: Bachelor of Engineering",
                DocumentType::ResidencePermit,
            ),
            (
                "RESIDENCE PERMIT\nEmployment subject to a professional licence",
                DocumentType::ResidencePermit,
            ),
            (
                "PASSPORT\nHolder of a licence to practise medicine",
                DocumentType::Passport,
            ),
        ];
        for (text, expected) in cases {
            assert_eq!(detect(text), Some((expected, false)), "{text}");
        }
        // The certificate is compared with the first title printed, not the first in the keyword table: a
        // visa named further down doesn't put the degree ahead of the passport's own title. (Which of the
        // other titles is chosen still follows the table.)
        assert_ne!(
            detect("PASSPORT\nProfession: Doctor of Medicine\nVisa pages follow").map(|d| d.0),
            Some(DocumentType::Degree)
        );
        // A Chinese identity card or an Emirates ID that mentions a degree stays an identity card.
        assert_eq!(
            detect("居民身份证\n公民身份号码 11010519491231002X\n学历 硕士"),
            Some((DocumentType::NationalId, true))
        );
        assert_eq!(
            detect("Resident Identity Card\nEmirates ID 784-1990-1234567-6\nOccupation: Doctor of Medicine"),
            Some((DocumentType::NationalId, true))
        );
    }

    #[test]
    fn certificates_printing_the_holders_id_number() {
        // A Chinese clearance or licence to practise prints the holder's resident ID number: the title
        // decides, as on a driving licence, but only the number is checked, not the type.
        let clearance = "无犯罪记录证明\n身份证号码 11010519491231002X";
        assert_eq!(detect(clearance), Some((DocumentType::PoliceClearance, false)));
        let licence = "医师执业证书\n身份证号 11010519491231002X";
        assert_eq!(detect(licence), Some((DocumentType::ProfessionalLicence, false)));
        // Without a title the number still means an identity card.
        assert_eq!(
            detect("公民身份号码 11010519491231002X"),
            Some((DocumentType::NationalId, true))
        );
        // A UAE good conduct certificate names the holder's Emirates ID.
        let ae = "شهادة حسن سيرة وسلوك\nCertificate of Good Conduct\nEmirates ID 784-1990-1234567-6";
        assert_eq!(detect(ae), Some((DocumentType::PoliceClearance, false)));
        assert_eq!(
            detect("Emirates ID 784-1990-1234567-6"),
            Some((DocumentType::NationalId, true))
        );
    }

    #[test]
    fn education_words_dont_take_other_documents() {
        // "diploma" inside "diplomatic", in English and Arabic.
        assert_eq!(
            detect("DIPLOMATIC PASSPORT").map(|d| d.0),
            Some(DocumentType::Passport)
        );
        assert_eq!(detect("جواز سفر دبلوماسي"), None);
        // "master" on a payment card.
        assert_eq!(
            detect("MASTERCARD\n5555 5555 5555 4444"),
            Some((DocumentType::BankCard, true))
        );
        assert_eq!(detect("Postmaster of the village").map(|d| d.0), None);
        assert_eq!(detect("Headmaster\nof the school").map(|d| d.0), None);
        // A licence to practise isn't a master's degree.
        assert_eq!(
            detect("Master’s Licence to Practise").map(|d| d.0),
            Some(DocumentType::ProfessionalLicence)
        );
        // "Degree of" alone names no qualification.
        assert_eq!(detect("Degree of disability: 60%").map(|d| d.0), None);
        // A wrapped title only counts when it starts in its own row: a passport's title isn't joined to a
        // degree named below it.
        assert_eq!(
            detect("PASSPORT\nBachelor of Engineering").map(|d| d.0),
            Some(DocumentType::Passport)
        );
        // A driving licence isn't a licence to practise, nor an identity card a degree.
        assert_eq!(
            detect("DRIVING LICENCE\nCategories B").map(|d| d.0),
            Some(DocumentType::DrivingLicence)
        );
        assert_eq!(
            detect("结婚证").map(|d| d.0),
            Some(DocumentType::MarriageCertificate)
        );
        assert_eq!(
            detect("出生医学证明").map(|d| d.0),
            Some(DocumentType::BirthCertificate)
        );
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
        // The new types sit with their category, below the common ones.
        for t in [
            DocumentType::Degree,
            DocumentType::PoliceClearance,
            DocumentType::ProfessionalLicence,
        ] {
            assert!(!DocumentType::COMMON.contains(&t));
        }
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
        let clearance = date_field_hint(DocumentType::PoliceClearance, "expiry_date", t);
        assert_eq!(clearance.initial, Date::new(2026, 12, 1).unwrap());
        let awarded = date_field_hint(DocumentType::Degree, "issue_date", t);
        assert_eq!(awarded.latest, Some(t));
    }
}
