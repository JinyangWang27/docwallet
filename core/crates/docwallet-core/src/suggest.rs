//! Field suggestions from OCR text. Suggestions are never authoritative:
//! `verified` is true only when a checksum confirms the value.

use crate::date::Date;
use crate::mrz::{parse_mrz, MrzResult};
use crate::template::{template, DocumentType, FieldKind};
use crate::validate::{cn_resident_id_valid, iban_length, iban_valid, luhn_valid, normalize};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FieldSuggestion {
    pub key: String,
    pub value: String,
    pub verified: bool,
}

pub fn suggest_fields(document_type: DocumentType, ocr_text: &str, today: Date) -> Vec<FieldSuggestion> {
    let tpl = template(document_type);
    let has = |key: &str| tpl.fields.iter().any(|f| f.key == key);
    let mut out = Vec::new();
    let mut push = |key: &str, value: String, verified: bool| {
        if has(key) && !value.is_empty() && !out.iter().any(|s: &FieldSuggestion| s.key == key) {
            out.push(FieldSuggestion {
                key: key.into(),
                value,
                verified,
            });
        }
    };

    if has("mrz") {
        if let Some(m) = parse_mrz(ocr_text, today) {
            push_mrz(&m, &mut push);
        }
    }
    // Chinese resident ID card, and Chinese driving licence, whose number (证号) is the holder's resident ID
    // number: after the MRZ (whose values win), before unverified labels. On a licence only a number printed
    // as its 证号 counts; any other is the ID card of supporting material, not the licence number.
    let cn_id = match document_type {
        DocumentType::NationalId => find_cn_resident_id(ocr_text, today),
        DocumentType::DrivingLicence => find_cn_licence_number(ocr_text, today),
        _ => None,
    };
    if let Some((number, birth)) = cn_id {
        // The 17th digit is odd for men and even for women.
        let sex = if (number.as_bytes()[16] - b'0') % 2 == 1 {
            "M"
        } else {
            "F"
        };
        push("document_number", number, true);
        push("date_of_birth", birth.to_string(), true);
        push("sex", sex.into(), true);
    }
    // A name after "姓名" (Chinese ID cards, licences). After the MRZ, whose names win.
    if let Some(name) = find_cn_name(ocr_text) {
        let (surname, given) = split_cn_name(&name);
        if let Some(surname) = surname {
            push("surname", surname, false);
        }
        push("given_names", given, false);
    }
    // A degree's `issue_date` is its award date: only a date printed as one counts, never a reissued
    // certificate's "Date of issue" (dropped at the end when no award date was found).
    let award_date = (document_type == DocumentType::Degree)
        .then(|| find_after_labels(ocr_text, AWARD_DATE_LABELS, find_date))
        .flatten();
    if let Some(date) = award_date.clone() {
        push("issue_date", date, false);
    }
    if let Some((issue, expiry)) = find_validity_period(ocr_text) {
        push("issue_date", issue.to_string(), false);
        if let Some(expiry) = expiry {
            push("expiry_date", expiry.to_string(), false);
        }
    }
    // After the MRZ, so checked values win; fills only what the MRZ lacks (or everything without one).
    // A passport's own number is its document number; on a visa it's the holder's passport.
    // A licence to practise's number is read by `push_certificate_fields`, which keeps the holder's ID out.
    push_labelled(ocr_text, &mut |key: &str, value, verified| {
        let key = match (document_type, key) {
            (DocumentType::Passport, "passport_number") => "document_number",
            (DocumentType::ProfessionalLicence, "document_number") => return,
            _ => key,
        };
        push(key, value, verified)
    });
    // After labelled dates, so a date printed beside its own label wins.
    push_paired_dates(ocr_text, &mut push);
    push_labelled_places(ocr_text, &mut push);
    push_labelled_names(ocr_text, &mut push);
    push_sex(ocr_text, &mut push);
    if document_type == DocumentType::Visa {
        push_visa_fields(ocr_text, &mut push);
    }
    if document_type == DocumentType::NationalId {
        if let Some((number, verified)) = find_emirates_id(ocr_text) {
            push("document_number", number, verified);
        }
    }
    if document_type == DocumentType::InsuranceCard {
        push_ehic_fields(ocr_text, &mut push);
    }
    if document_type == DocumentType::DrivingLicence {
        push_numbered_licence_fields(ocr_text, &mut push);
    }
    if matches!(
        document_type,
        DocumentType::Degree | DocumentType::PoliceClearance | DocumentType::ProfessionalLicence
    ) {
        push_certificate_fields(document_type, ocr_text, &mut push);
    }
    if document_type == DocumentType::Degree {
        push_degree_fields(ocr_text, &mut push);
    }
    if has("iban") {
        if let Some(iban) = find_iban(ocr_text) {
            push("iban", iban, true);
        }
    }
    if has("card_number") {
        if let Some(card) = find_card_number(ocr_text) {
            push("card_number", card, true);
        }
    }
    if has("card_expiry") {
        if let Some(exp) = find_month_year(ocr_text) {
            push("card_expiry", exp, false);
        }
    }
    // A whole name after one "Name" label (UAE driving licences and Emirates ID cards), split here. Last,
    // and only when nothing above found a surname or given names: the MRZ and specific labels win.
    let has_name = out.iter().any(|s| s.key == "surname" || s.key == "given_names");
    if FULL_NAME_TYPES.contains(&document_type) && has("surname") && has("given_names") && !has_name {
        if let Some(name) = find_full_name(ocr_text) {
            let (surname, given) = split_full_name(&name);
            for (key, value) in [("surname", surname), ("given_names", given)] {
                if !value.is_empty() {
                    out.push(FieldSuggestion {
                        key: key.into(),
                        value,
                        verified: false,
                    });
                }
            }
        }
    }
    if document_type == DocumentType::Degree && award_date.is_none() {
        out.retain(|s| s.key != "issue_date");
    }
    out
}

/// Documents read with `find_full_name`: cards that print the whole name after one "Name" label, such as
/// UAE driving licences and Emirates ID cards (which expatriates hold as their residence permit). Not
/// passports and visas: their MRZ names the holder, and a bare "Name" there is often another person's
/// (a sponsor's, a parent's).
const FULL_NAME_TYPES: [DocumentType; 3] = [
    DocumentType::DrivingLicence,
    DocumentType::NationalId,
    DocumentType::ResidencePermit,
];

/// Labels of a whole name. English first: a Latin name is what the name fields hold.
const FULL_NAME_LABELS: [&str; 3] = ["name", "الاسم", "الإسم"];

/// Arabic labels of other fields on UAE cards. A row holding one is a label row, not the Arabic name, and
/// Arabic text after a "Name" row that is not one of them is a value.
const ARABIC_FIELD_LABELS: &[&str] = &[
    "الجنسية",
    "الجنس",
    "الميلاد",
    "الإصدار",
    "الاصدار",
    "الانتهاء",
    "الإنتهاء",
    "رقم",
    "المهنة",
    "العنوان",
    "التوقيع",
    "فصيلة",
    "مكان",
    "تاريخ",
];

/// Whether `s` holds an Arabic label of another field.
fn has_arabic_field_label(s: &str) -> bool {
    s.split(|c: char| !c.is_alphabetic())
        .any(|w| ARABIC_FIELD_LABELS.contains(&w))
}

/// Words of other fields' labels that are never part of a name: a row holding one is a label, not the
/// name (e.g. "Nationality" below an empty "Name" row).
const NOT_NAME_WORDS: &[&str] = &[
    "nationality",
    "profession",
    "occupation",
    "sex",
    "gender",
    "licence",
    "license",
    "date",
    "birth",
    "issue",
    "expiry",
    "place",
    "traffic",
    "card",
    "number",
    "signature",
    "blood",
    "emirates",
    "of",
];

/// The whole name after a "Name" (or Arabic "الاسم") label: on its row ("Name ABDULLAH ALI", "Name: …",
/// "Name ABDULLAH ALI الاسم …") or on one of the two rows below a label row, skipping a row in Arabic only
/// (the Arabic name). Only the Latin part is taken: an Arabic-only name gives nothing. The label must
/// start the row's Latin text, so "Cardholder name", "Bank name" and "Mother's name" don't count, nor
/// "Name of father"; "Surname" and "Given names" aren't the whole word.
fn find_full_name(text: &str) -> Option<String> {
    let lines: Vec<&str> = text.lines().collect();
    // A document labelling its surname or given names splits the name itself, even where those labels'
    // values couldn't be read.
    if lines.iter().any(|l| has_name_part_label(&fold_label_text(l))) {
        return None;
    }
    let latin = |c: char| c.is_alphabetic() && (c as u32) < 0x250;
    // The Latin name at the start of `s`, up to the first character in another script or a digit, or the
    // first word of another field's label ("Name: SAMI SAMPLE Nationality: …"). A row with a number before
    // its first Latin letter holds no name ("784-1234-1134567-AE").
    let name_in = |s: &str| -> Option<String> {
        let start = s.find(latin)?;
        if s[..start].chars().any(|c| c.is_ascii_digit()) {
            return None;
        }
        let s = &s[start..];
        let end = s
            .find(|c: char| !(latin(c) || c.is_whitespace() || "'’‘-.".contains(c)))
            .unwrap_or(s.len());
        let all: Vec<&str> = s[..end].split_whitespace().collect();
        let is_label_word = |w: &str| {
            let folded = fold_label_text(w);
            NOT_NAME_WORDS.contains(&folded.trim_matches(|c: char| !c.is_alphanumeric()))
        };
        let n = all.iter().position(|w| is_label_word(w)).unwrap_or(all.len());
        // A label with no value after it on the row ends a header row of labels ("Name Sex Nationality",
        // which OCR may read as "Name Dron Nationality"): not a name followed by another field's value.
        // An Arabic value counts ("Nationality: الإمارات"); an Arabic label doesn't.
        let after = &s[end..];
        let value_after = after.chars().any(|c| latin(c) || c.is_ascii_digit())
            || (after.chars().any(char::is_alphabetic) && !has_arabic_field_label(after));
        if n + 1 == all.len() && !value_after {
            return None;
        }
        let words = &all[..n];
        let s = words.join(" ");
        let s = s.trim_matches(|c: char| c.is_whitespace() || ".-'’‘".contains(c));
        let ok = s.chars().filter(|&c| latin(c)).count() >= 2
            && s.starts_with(|c: char| latin(c) && c.is_uppercase())
            && !has_field_label(s);
        ok.then(|| s.to_string())
    };
    let is_label_row =
        |line: &str| has_field_label(line) || label_end(line).is_some() || has_arabic_field_label(line);
    FULL_NAME_LABELS.iter().find_map(|label| {
        lines.iter().enumerate().find_map(|(i, line)| {
            let end = full_name_label_end(line, label)?;
            let rest = &line[end..];
            let rest = rest.trim_start_matches(|c: char| c.is_whitespace() || ":：.-/".contains(c));
            // Up to another field's label on the row: "Name: SAM SAMPLE Date of Birth …".
            let folded = fold_label_text(rest);
            let stop = LABELS
                .iter()
                .chain(PLACE_LABELS.iter())
                .flat_map(|(_, labels)| labels.iter())
                .filter_map(|l| label_positions(&folded, l).next())
                .min()
                .map_or(rest.len(), |p| unfolded_offset(rest, &folded, p));
            let inline = &rest[..stop];
            if inline.chars().any(latin) {
                return name_in(inline);
            }
            // Another field has started on the label's row ("Name Place of Birth"): what is below is its value.
            if stop < rest.len() {
                return None;
            }
            // A label row ("Name", "Name الاسم", "الاسم سام"): the name is on a row below.
            lines[i + 1..]
                .iter()
                .take(2)
                .take_while(|next| !is_label_row(next))
                .find(|next| next.chars().any(latin))
                .and_then(|next| name_in(next))
        })
    })
}

/// Where a whole-name label ends in `line`, if the row starts with it (after any non-Latin text, such as
/// an Arabic label printed first) and it isn't part of a longer label ("Name of father", "Name/Surname").
fn full_name_label_end(line: &str, label: &str) -> Option<usize> {
    let folded = fold_label_text(line);
    let p = folded.match_indices(label).map(|(p, _)| p).find(|&p| {
        let before = folded[..p].chars().next_back();
        let after = folded[p + label.len()..].chars().next();
        !before.is_some_and(char::is_alphanumeric) && !after.is_some_and(char::is_alphanumeric)
    })?;
    // Nothing Latin before the label: "Cardholder name", "Bank name", "Mother's name" are other fields.
    if folded[..p]
        .chars()
        .any(|c| c.is_alphabetic() && (c as u32) < 0x250)
    {
        return None;
    }
    let end = p + label.len();
    let rest = folded[end..].trim_start_matches(|c: char| c.is_whitespace() || ":：.-/".contains(c));
    let first = rest.split_whitespace().next().unwrap_or("");
    if ["of", "s", "(s)"].contains(&first) || has_name_part_label(rest) {
        return None;
    }
    Some(unfolded_offset(line, &folded, end))
}

/// Whether a (folded) row holds a surname or given-name label.
fn has_name_part_label(folded: &str) -> bool {
    NAME_LABELS.iter().flat_map(|(_, labels)| labels.iter()).any(|l| {
        folded.match_indices(l).any(|(p, _)| {
            let before = folded[..p].chars().next_back();
            let after = folded[p + l.len()..].chars().next();
            !before.is_some_and(char::is_alphanumeric) && !after.is_some_and(char::is_alphanumeric)
        })
    })
}

/// Where any whole-name label ends in a row that starts with one.
fn label_end(line: &str) -> Option<usize> {
    FULL_NAME_LABELS.iter().find_map(|l| full_name_label_end(line, l))
}

/// Particles that belong to the family name that follows them ("Al Cadi", "Bin Rashid").
const FAMILY_NAME_PARTICLES: &[&str] = &["al", "el", "bin", "bint", "ibn", "abu", "bu", "ben"];

/// Splits a whole name, printed given name first, into (surname, given names). The surname is the last
/// word, with a particle directly before it ("Abdullah Ali Al Cadi" → "Al Cadi" / "Abdullah Ali"); a
/// particle is only taken while a given name is left. A single word is a given name only.
pub(crate) fn split_full_name(name: &str) -> (String, String) {
    let words: Vec<&str> = name.split_whitespace().collect();
    if words.len() < 2 {
        return (String::new(), words.join(" "));
    }
    let mut start = words.len() - 1;
    if start >= 2 && FAMILY_NAME_PARTICLES.contains(&words[start - 1].to_lowercase().as_str()) {
        start -= 1;
    }
    (words[start..].join(" "), words[..start].join(" "))
}

fn push_mrz(m: &MrzResult, push: &mut impl FnMut(&str, String, bool)) {
    let c = &m.checks;
    // Name and country fields are not covered by check digits.
    push("surname", m.surname.clone(), false);
    push("given_names", m.given_names.clone(), false);
    push("document_number", m.document_number.clone(), c.document_number);
    push("nationality", m.nationality.clone(), false);
    push("issuing_country", m.issuing_country.clone(), false);
    push(
        "date_of_birth",
        m.birth_date.map(|d| d.to_string()).unwrap_or_default(),
        c.birth_date,
    );
    push("sex", m.sex.clone(), false);
    push(
        "expiry_date",
        m.expiry_date.map(|d| d.to_string()).unwrap_or_default(),
        c.expiry_date,
    );
    if m.format == crate::mrz::MrzFormat::Td3 {
        push("personal_number", m.optional_data.clone(), c.personal_number);
    }
    push("mrz", m.raw.clone(), m.valid);
}

/// Lowercase, unaccented labels per field, for documents (or fields) without an MRZ. English first, then
/// what the same field is called on German, French, Spanish, Italian, Dutch and Portuguese documents.
/// Labels of up to four letters ("dob", "exp") only count as whole words.
const LABELS: [(&str, &[&str]); 5] = [
    (
        "date_of_birth",
        &[
            "date of birth",
            "birth date",
            "dob",
            "geburtsdatum",
            "geburtstag",
            "date de naissance",
            "fecha de nacimiento",
            "data di nascita",
            "data de nascimento",
            "geboortedatum",
            "出生日期",
        ],
    ),
    (
        "issue_date",
        &[
            "issue date",
            "issuing date",
            "date of issue",
            "issued",
            "iss",
            "ausstellungsdatum",
            "ausgestellt am",
            "date de delivrance",
            "fecha de expedicion",
            "data di rilascio",
            "data de emissao",
            "datum van afgifte",
            "afgiftedatum",
            "签发日期",
        ],
    ),
    (
        "expiry_date",
        &[
            "expiry date",
            "date of expiry",
            "expiration date",
            "card expiry",
            "valid until",
            "expires",
            "exp",
            "gultig bis",
            "ablaufdatum",
            "date d'expiration",
            "date de fin de validite",
            "valable jusqu'au",
            "fecha de caducidad",
            "valido hasta",
            "data di scadenza",
            "scadenza",
            "data de validade",
            "geldig tot",
            "有效期至",
            "enter before",
            "请于此前入境",
        ],
    ),
    (
        "document_number",
        &[
            "license no",
            "licence no",
            "license number",
            "licence number",
            "document no",
            "documentnummer",
        ],
    ),
    ("passport_number", &["passport no", "护照号码"]),
];

/// Lowercase without the accents of western European labels, so "Gültig bis" and OCR's "Gultig bis"
/// (accents are often lost) both read "gultig bis". Typographic apostrophes become plain ones.
pub(crate) fn fold_label_text(line: &str) -> String {
    line.to_lowercase()
        .chars()
        .map(|c| match c {
            'à' | 'á' | 'â' | 'ã' | 'ä' | 'å' => 'a',
            'ç' => 'c',
            'è' | 'é' | 'ê' | 'ë' => 'e',
            'ì' | 'í' | 'î' | 'ï' => 'i',
            'ñ' => 'n',
            'ò' | 'ó' | 'ô' | 'õ' | 'ö' => 'o',
            'ù' | 'ú' | 'û' | 'ü' => 'u',
            '’' | '‘' | '`' | '´' => '\'',
            other => other,
        })
        .collect()
}

/// The byte offset in `line` of byte offset `b` in `fold_label_text(line)`. Folding maps character to
/// character (accents dropped, so byte lengths differ), so offsets carry over by character count.
fn unfolded_offset(line: &str, folded: &str, b: usize) -> usize {
    let n = folded.get(..b).map_or(0, |f| f.chars().count());
    line.char_indices().nth(n).map_or(line.len(), |(i, _)| i)
}

/// Whether a row holds any known field label.
fn has_field_label(line: &str) -> bool {
    let folded = fold_label_text(line);
    LABELS
        .iter()
        .chain(PLACE_LABELS.iter())
        .chain(NAME_LABELS.iter())
        .flat_map(|(_, labels)| labels.iter())
        .chain(BOUNDARY_LABELS.iter())
        .any(|l| label_positions(&folded, l).next().is_some())
}

/// Positions where `label` occurs in `line`. Short labels must stand alone as a word: "exp" is not a
/// label inside "expedition", nor "iss" inside "permission".
pub(crate) fn label_positions<'a>(line: &'a str, label: &'a str) -> impl Iterator<Item = usize> + 'a {
    let b = line.as_bytes();
    line.match_indices(label).map(|(p, _)| p).filter(move |&p| {
        let end = p + label.len();
        label.len() > 4
            || ((p == 0 || !b[p - 1].is_ascii_alphanumeric())
                && !b.get(end).is_some_and(u8::is_ascii_alphanumeric))
    })
}

/// Values printed after a label on the same line, or on a label-free line below ("Expiry Date 15-10-2027").
/// Never verified: nothing checks them.
fn push_labelled(text: &str, push: &mut impl FnMut(&str, String, bool)) {
    let lines: Vec<String> = text.lines().map(fold_label_text).collect();
    // Where each known label starts, with its field.
    let labels_in = |line: &str| -> Vec<(&str, usize)> {
        LABELS
            .iter()
            .flat_map(|(key, labels)| labels.iter().map(move |l| (*key, l)))
            .flat_map(|(key, l)| label_positions(line, l).map(move |p| (key, p)))
            .collect()
    };
    for (key, labels) in LABELS {
        let find = |s: &str| {
            if key.ends_with("number") {
                find_labelled_number(s)
            } else {
                find_date(s)
            }
        };
        let value = lines.iter().enumerate().find_map(|(i, line)| {
            let end = labels
                .iter()
                .filter_map(|l| label_positions(line, l).next().map(|p| p + l.len()))
                .min()?;
            // Labels of other fields bound the value ("Geboortedatum/Date of Birth" is one field).
            let others: Vec<usize> = labels_in(line)
                .into_iter()
                .filter(|&(k, _)| k != key)
                .map(|(_, p)| p)
                .collect();
            let stop = others
                .iter()
                .copied()
                .filter(|&p| p >= end)
                .min()
                .unwrap_or(line.len());
            // The line below is this field's value only if neither line names another field.
            find(&line[end..stop]).or_else(|| {
                lines
                    .get(i + 1)
                    .filter(|next| others.is_empty() && labels_in(next).is_empty())
                    .and_then(|next| find(next))
            })
        });
        if let Some(value) = value {
            push(key, value, false);
        }
    }
}

/// Labels of place fields. Kept apart from `LABELS`: on passports a place shares its row with a date label
/// ("Place of birth   Date of issue"), and a second label on that row would stop the date being read from
/// the row below. "place of iss" also matches OCR's "Place of issuc".
const PLACE_LABELS: [(&str, &[&str]); 2] = [
    (
        "place_of_birth",
        &[
            "place of birth",
            "出生地点",
            "geburtsort",
            "lieu de naissance",
            "lugar de nacimiento",
            "luogo di nascita",
            "geboorteplaats",
            "local de nascimento",
        ],
    ),
    (
        "place_of_issue",
        &[
            "place of issue",
            "place of iss",
            "签发地点",
            "ausstellungsort",
            "lieu de delivrance",
            "lugar de expedicion",
            "luogo di rilascio",
            "plaats van afgifte",
        ],
    ),
];

/// Labels of fields printed below places on passports. They only end a place value.
const BOUNDARY_LABELS: &[&str] = &[
    "authority",
    "签发机关",
    "signature",
    "签名",
    "behorde",
    "autorite",
    "autoridad",
    "autorita",
    "autoriteit",
];

/// A place in Latin capitals on one of the two rows below its label, e.g. "SHANGHAI" from
/// "上海/SHANGHAI 12 10月/OCT 2022" or "THE HAGUE" below a row holding only "海牙" and a date. A row's
/// place ends at its first digit (dates printed beside it); of a bilingual "上海/SHANGHAI" the Latin part
/// after the slash is taken. Never verified.
fn push_labelled_places(text: &str, push: &mut impl FnMut(&str, String, bool)) {
    let lines: Vec<&str> = text.lines().collect();
    // Where labels of fields other than `key` start in a folded line: each ends the place value before it.
    let label_starts = |folded: &str, key: &str| -> Vec<usize> {
        PLACE_LABELS
            .iter()
            .chain(LABELS.iter())
            .filter(|(k, _)| *k != key)
            .flat_map(|(_, labels)| labels.iter().copied())
            .chain(BOUNDARY_LABELS.iter().copied())
            .flat_map(|l| label_positions(folded, l).collect::<Vec<_>>())
            .collect()
    };
    // Rows below the label must be in capitals, as passports print places (OCR noise there is often mixed
    // case). Text after the label on its own row may be title case: "Place of birth: Shanghai".
    let place_in = |s: &str, any_case: bool| -> Option<String> {
        let head = s.split(|c: char| c.is_ascii_digit()).next().unwrap_or("");
        let latin = head
            .rsplit(['/', '／'])
            .next()
            .unwrap_or("")
            .trim_matches(|c: char| c.is_whitespace() || ":.-".contains(c));
        // Latin letters, accented ones included ("Montréal", "MÜNCHEN"); not Chinese or Cyrillic.
        let latin_letter = |c: char| c.is_alphabetic() && (c as u32) < 0x250;
        let letter = |c: char| latin_letter(c) && (any_case || !c.is_lowercase());
        let ok = latin.chars().filter(|&c| latin_letter(c)).count() >= 3
            && latin.starts_with(|c: char| latin_letter(c) && c.is_uppercase())
            && latin.chars().all(|c| letter(c) || " .'-".contains(c));
        ok.then(|| latin.to_string())
    };
    for (key, labels) in PLACE_LABELS {
        let value = lines.iter().enumerate().find_map(|(i, line)| {
            let folded = fold_label_text(line);
            // The value starts after the last of this field's labels on the row, so a translation
            // ("出生地点/Place of birth: …") is skipped, and "place of issue" counts over "place of iss".
            let end = labels
                .iter()
                .flat_map(|l| label_positions(&folded, l).map(move |p| p + l.len()))
                .max()?;
            let stop = label_starts(&folded, key)
                .into_iter()
                .filter(|&p| p >= end)
                .min()
                .unwrap_or(folded.len());
            let inline = line
                .get(unfolded_offset(line, &folded, end)..unfolded_offset(line, &folded, stop))
                .unwrap_or("");
            // After a slash: "上海/Shanghai", but not a label's translation, even cut short by OCR
            // ("… /Date of expir").
            let after_slash = inline.rsplit(['/', '／']).next().unwrap_or("");
            let first = fold_label_text(after_slash.split_whitespace().next().unwrap_or(""));
            let is_label = LABELS
                .iter()
                .chain(PLACE_LABELS.iter())
                .chain(NAME_LABELS.iter())
                .flat_map(|(_, labels)| labels.iter())
                .any(|l| !first.is_empty() && l.split_whitespace().next() == Some(first.as_str()));
            let inline = if is_label { "" } else { inline };
            place_in(inline, true).or_else(|| {
                lines[i + 1..]
                    .iter()
                    .take(2)
                    .take_while(|next| label_starts(&fold_label_text(next), "").is_empty())
                    .find_map(|next| place_in(next, false))
            })
        });
        if let Some(value) = value {
            push(key, value, false);
        }
    }
}

/// Rows naming two dates side by side ("Date of Expiry   Date of Issue") over a row with two dates: each
/// date goes to the label above it, in order. `push_labelled` can't read these, since a second label on the
/// row hides the row below. Never verified.
fn push_paired_dates(text: &str, push: &mut impl FnMut(&str, String, bool)) {
    let lines: Vec<&str> = text.lines().collect();
    for pair in lines.windows(2) {
        // A header row holds labels only; a row with its own dates is read label by label.
        if !all_dates(pair[0]).is_empty() {
            continue;
        }
        let folded = fold_label_text(pair[0]);
        let mut found: Vec<(usize, &str)> = Vec::new();
        for (key, labels) in LABELS
            .iter()
            .filter(|(k, _)| k.ends_with("date") || *k == "date_of_birth")
        {
            if let Some(p) = labels
                .iter()
                .filter_map(|l| label_positions(&folded, l).next())
                .min()
            {
                found.push((p, key));
            }
        }
        if found.len() < 2 {
            continue;
        }
        found.sort();
        if has_field_label(pair[1]) {
            continue; // labels repeated beside their values: push_labelled reads those
        }
        let dates = all_dates(pair[1]);
        if dates.len() == found.len() {
            for ((_, key), date) in found.into_iter().zip(dates) {
                push(key, date, false);
            }
        }
    }
}

/// Every date in a row, in order: numeric ("27/06/2023"), spaced ("09 MAR 2014") or compact ("09DEC2011").
fn all_dates(row: &str) -> Vec<String> {
    let words: Vec<&str> = row.split_whitespace().collect();
    let mut out = Vec::new();
    let mut i = 0;
    while i < words.len() {
        if let Some(d) = find_numeric_date(words[i]).or_else(|| compact_month_date(words[i])) {
            out.push(d);
            i += 1;
        } else if let Some(d) = words
            .get(i..i + 3)
            .and_then(|w| find_spaced_month_date(&w.join(" ")))
        {
            out.push(d);
            i += 3;
        } else {
            i += 1;
        }
    }
    out
}

/// Labels of name fields. Kept apart from `LABELS` for the same reason as places.
const NAME_LABELS: [(&str, &[&str]); 2] = [
    (
        "surname",
        &[
            "surname",
            "naam",
            "nachname",
            "apellidos",
            "cognome",
            "achternaam",
        ],
    ),
    (
        "given_names",
        &[
            "given names",
            "voornamen",
            "vornamen",
            "prenom",
            "nombre",
            "prenoms",
        ],
    ),
];

/// A name in Latin letters after its label, or alone on the row below ("naam / surname" over "De Bruijn").
/// Never verified.
fn push_labelled_names(text: &str, push: &mut impl FnMut(&str, String, bool)) {
    let lines: Vec<&str> = text.lines().collect();
    let name_in = |s: &str| -> Option<String> {
        let s = s.trim_matches(|c: char| c.is_whitespace() || ":.-/".contains(c));
        let letter = |c: char| c.is_alphabetic() && (c as u32) < 0x250;
        (s.chars().filter(|&c| letter(c)).count() >= 2
            && s.starts_with(|c: char| letter(c) && c.is_uppercase())
            && s.chars().all(|c| letter(c) || " '-".contains(c)))
        .then(|| s.to_string())
    };
    // Whole words only: "naam" must not match the end of "Voornaam".
    let word_positions = |folded: &str, label: &str| -> Vec<usize> {
        folded
            .match_indices(label)
            .map(|(p, _)| p)
            .filter(|&p| {
                let before = folded[..p].chars().next_back();
                let after = folded[p + label.len()..].chars().next();
                !before.is_some_and(char::is_alphanumeric) && !after.is_some_and(char::is_alphanumeric)
            })
            .collect()
    };
    for (key, labels) in NAME_LABELS {
        let value = lines.iter().enumerate().find_map(|(i, line)| {
            let folded = fold_label_text(line);
            let end = labels
                .iter()
                .flat_map(|l| word_positions(&folded, l).into_iter().map(move |p| p + l.len()))
                .max()?;
            // Only when the row is just the label (and its translation): otherwise the next row may
            // belong to a label beside it.
            let rest = folded[end..].trim();
            if !rest.is_empty() && !rest.starts_with([':', '：']) {
                return None;
            }
            // Up to the next field's label: "Surname: DOE Given Names: JANE".
            let stop = NAME_LABELS
                .iter()
                .filter(|(k, _)| *k != key)
                .chain(LABELS.iter())
                .chain(PLACE_LABELS.iter())
                .flat_map(|(_, labels)| labels.iter())
                .flat_map(|l| word_positions(&folded, l))
                .filter(|&p| p >= end)
                .min()
                .unwrap_or(folded.len());
            let inline = &line[unfolded_offset(line, &folded, end)..unfolded_offset(line, &folded, stop)];
            name_in(inline).or_else(|| {
                lines
                    .get(i + 1)
                    .filter(|next| !has_field_label(next))
                    .and_then(|next| name_in(next))
            })
        });
        if let Some(value) = value {
            push(key, value, false);
        }
    }
}

/// Sex after its label or on the row below: "Sex : M", "V/F", "女/F". Only a single clear answer.
fn push_sex(text: &str, push: &mut impl FnMut(&str, String, bool)) {
    const SEX_LABELS: &[&str] = &["sex", "geslacht", "geschlecht", "sexe", "sexo", "sesso", "性别"];
    let lines: Vec<&str> = text.lines().collect();
    let sex_in = |s: &str| -> Option<&'static str> {
        // "M / F" is one marker: join the slash before taking the first word.
        let joined = s.replace(" / ", "/").replace("/ ", "/").replace(" /", "/");
        let word = joined.split_whitespace().next()?;
        let mut found: Vec<&str> = word
            .split(['/', '／'])
            .filter_map(|p| match p.trim_matches(|c: char| ":：".contains(c)) {
                "M" | "男" => Some("M"),
                "F" | "女" => Some("F"),
                "X" => Some("X"),
                _ => None,
            })
            .collect();
        found.dedup();
        (found.len() == 1).then(|| found[0])
    };
    let value = lines.iter().enumerate().find_map(|(i, line)| {
        let folded = fold_label_text(line);
        let end = SEX_LABELS
            .iter()
            .flat_map(|l| label_positions(&folded, l).map(move |p| p + l.len()))
            .max()?;
        let inline = &line[unfolded_offset(line, &folded, end)..];
        let inline = inline.trim_start_matches(|c: char| c.is_whitespace() || ":：".contains(c));
        sex_in(inline).or_else(|| lines.get(i + 1).and_then(|next| sex_in(next)))
    });
    if let Some(value) = value {
        push("sex", value.into(), false);
    }
}

/// Labels of a certificate's own number, on degrees, clearance certificates and licences to practise.
const CERTIFICATE_NUMBER_LABELS: &[&str] = &[
    "certificate no",
    "certificate number",
    "registration no",
    "registration number",
    "证书编号",
    "证书编码",
];

/// Generic number labels, read only when none of a certificate's own number labels has a number: a reference
/// may be an application's or a case file's ("Application Reference No." above "Licence No.").
const REFERENCE_NUMBER_LABELS: &[&str] = &["reference no", "reference number", "serial no", "serial number"];

/// Captions of the holder's identity number (a Chinese resident ID, an Emirates ID). A certificate's number
/// never runs into one, nor is it taken from the row below one.
const ID_NUMBER_LABELS: &[&str] = &[
    "公民身份号码",
    "身份证号码",
    "身份证号",
    "身份证",
    "身份号码",
    "emirates id",
    "id number",
    "id no",
    "identity number",
    "identity card",
    "رقم الهوية",
    "الهوية",
];

/// Labels of the day a degree was awarded.
const AWARD_DATE_LABELS: &[&str] = &[
    "date of award",
    "date awarded",
    "awarded on",
    "conferred on",
    "date of conferral",
    "date of conferment",
];

/// The number of a degree, clearance certificate or licence to practise, after its label (on the label's row
/// or the row below). It goes to whichever number field the template has: a licence's `document_number`,
/// the others' `certificate_number`. A licence's number may also be printed as its "Licence No." (a
/// `document_number` label of `LABELS`). Never verified. (A degree's award date is read first, in
/// `suggest_fields`.)
fn push_certificate_fields(
    document_type: DocumentType,
    text: &str,
    push: &mut impl FnMut(&str, String, bool),
) {
    let mut labels = CERTIFICATE_NUMBER_LABELS.to_vec();
    if document_type == DocumentType::ProfessionalLicence {
        let licence_labels = LABELS.iter().find(|(key, _)| *key == "document_number");
        labels.extend(licence_labels.into_iter().flat_map(|(_, l)| l.iter()));
    }
    let number = find_after_labels(text, &labels, find_certificate_number)
        .or_else(|| find_after_labels(text, REFERENCE_NUMBER_LABELS, find_certificate_number));
    if let Some(number) = number {
        push("certificate_number", number.clone(), false);
        push("document_number", number, false);
    }
}

/// Words that start a degree's name, folded, matched as whole words. Arabic names take the article ("ال").
const DEGREE_NAME_STARTS: &[&str] = &[
    "bachelor",
    "bachelors",
    "bachelor's",
    "baccalaureate",
    "master",
    "masters",
    "master's",
    "doctor of",
    "doctor in",
    "doctorate",
    "ph.d",
    "phd",
    "licentiate",
    "associate of",
    "associate degree",
    "higher national diploma",
    "postgraduate diploma",
    "graduate diploma",
    "advanced diploma",
    "diploma in",
    "diploma of",
    "بكالوريوس",
    "ماجستير",
    "دكتوراه",
    "دبلوم",
];

/// Words that end a degree's name inside a sentence ("Bachelor of Science on 30 June 2019", "… from the
/// University of Example").
const DEGREE_NAME_ENDS: &[&str] = &[
    "on",
    "having",
    "at",
    "from",
    "awarded",
    "conferred",
    "upon",
    "to",
    "by",
    "who",
    "which",
    "this",
    "has",
    "have",
];

/// Words that name a school, folded and matched as whole words.
const INSTITUTION_WORDS: &[&str] = &[
    "university",
    "college",
    "institute",
    "polytechnic",
    "academy",
    "school of",
    "universite",
    "universitat",
    "universidad",
    "universita",
    "universiteit",
    "hochschule",
    "جامعة",
    "كلية",
    "معهد",
];

/// Labels of a degree's subject, folded.
const FIELD_OF_STUDY_LABELS: &[&str] = &[
    "field of study",
    "majoring in",
    "major in",
    "major",
    "specialisation",
    "specialization",
    "discipline",
];

/// The broad disciplines of Chinese degrees, printed before 学士, 硕士 or 博士 ("工学学士学位").
const CN_DISCIPLINES: &[&str] = &[
    "哲学",
    "经济学",
    "法学",
    "教育学",
    "文学",
    "历史学",
    "理学",
    "工学",
    "农学",
    "医学",
    "军事学",
    "管理学",
    "艺术学",
    "交叉学科",
];

/// A degree's name, subject and school: "Bachelor of Science in Computer Science" is the qualification
/// "Bachelor of Science" in "Computer Science"; "授予工学学士学位" the qualification 工学学士学位.
fn push_degree_fields(text: &str, push: &mut impl FnMut(&str, String, bool)) {
    let (qualification, field) = find_degree_name(text).or_else(|| find_cn_degree(text)).unzip();
    if let Some(qualification) = qualification {
        push("qualification", qualification, false);
    }
    // A bilingual certificate may name the degree in English and print the subject in Chinese.
    let field = field
        .flatten()
        .or_else(|| find_field_of_study(text))
        .or_else(|| find_cn_field_of_study(text));
    if let Some(field) = field {
        push("field_of_study", field, false);
    }
    if let Some(institution) = find_institution(text) {
        push("institution", institution, false);
    }
}

/// `s` up to the first of `stops` (folded, whole words) or digit, without trailing punctuation.
fn cut_phrase(s: &str, stops: &[&str]) -> String {
    let folded = fold_label_text(s);
    let mut end = stops
        .iter()
        .filter_map(|w| crate::detect::word_positions(&folded, w).next())
        .chain(field_label_starts(&folded).into_iter().filter(|&p| p > 0))
        .chain(folded.find(|c: char| c.is_ascii_digit() || matches!(c, ',' | ';' | '，' | '、' | '。' | '،')))
        .min()
        .unwrap_or(folded.len());
    end = unfolded_offset(s, &folded, end);
    s[..end]
        .trim()
        .trim_end_matches(['.', ':', '-', '/', '：'])
        .trim()
        .to_string()
}

/// A degree's name in Latin or Arabic script, with the subject after "in" ("في"), if any.
fn find_degree_name(text: &str) -> Option<(String, Option<String>)> {
    let lines: Vec<&str> = text.lines().collect();
    lines.iter().enumerate().find_map(|(i, line)| {
        let folded = fold_label_text(line);
        let start_in = |s: &str, limit: usize| {
            DEGREE_NAME_STARTS
                .iter()
                .filter_map(|w| crate::detect::word_positions(s, w).find(|&p| p < limit))
                .min()
        };
        let mut rest = match start_in(&folded, folded.len()) {
            Some(start) => line[unfolded_offset(line, &folded, start)..].trim().to_string(),
            None => {
                // A start that itself wraps ("DOCTOR" above "OF PHILOSOPHY"), begun in this row.
                let joined = format!("{} {}", line.trim_end(), lines.get(i + 1)?.trim());
                let joined_folded = fold_label_text(&joined);
                let start = start_in(&joined_folded, fold_label_text(line.trim_end()).len())?;
                return degree_name_parts(&joined[unfolded_offset(&joined, &joined_folded, start)..]);
            }
        };
        // A title in large type wraps: "MASTER" above "OF SCIENCE", "Bachelor of" above "Arts".
        let rest_folded = fold_label_text(&rest);
        let words = rest_folded.split_whitespace().count();
        // Only a row that carries the title on is joined: "PhD" above the holder's name stays "PhD".
        let next = lines.get(i + 1).map(|n| fold_label_text(n.trim()));
        let continues = next
            .as_deref()
            .is_some_and(|n| n.starts_with("of ") || n.starts_with("in "));
        let wraps = (words == 1 && continues) || rest_folded.ends_with(" of") || rest_folded.ends_with(" in");
        if let Some(next) = lines.get(i + 1).filter(|_| wraps) {
            rest = format!("{rest} {}", next.trim());
        }
        degree_name_parts(&rest)
    })
}

/// A degree's name and its subject from the text that starts with the name.
fn degree_name_parts(rest: &str) -> Option<(String, Option<String>)> {
    // A subject label on the row ("Bachelor of Arts   Major: History") ends the name.
    let stops: Vec<&str> = DEGREE_NAME_ENDS
        .iter()
        .chain(FIELD_OF_STUDY_LABELS)
        .copied()
        .collect();
    let name = cut_phrase(rest, &stops);
    let folded_name = fold_label_text(&name);
    // The subject follows "in" (or Arabic "في"); a name printed alone has none.
    let split = [" in ", " في "]
        .iter()
        .filter_map(|sep| folded_name.find(sep).map(|p| (p, sep.len())))
        .min();
    let (qualification, field) = match split {
        Some((p, len)) => {
            let at = unfolded_offset(&name, &folded_name, p);
            let after = unfolded_offset(&name, &folded_name, p + len);
            let field = name[after..].trim().to_string();
            (
                name[..at].trim().to_string(),
                (!field.is_empty()).then_some(field),
            )
        }
        None => (name, None),
    };
    // A sentence isn't a degree's name.
    let n = qualification.split_whitespace().count();
    (n > 0 && n <= 8 && qualification.chars().count() <= 80).then_some((qualification, field))
}

/// A Chinese degree: the one awarded ("授予工学学士学位"), else the first named, with its discipline when
/// one is printed before it ("工学学士学位"). The subject is read from "…专业".
fn find_cn_degree(text: &str) -> Option<(String, Option<String>)> {
    let compact: String = text.chars().filter(|c| !c.is_whitespace()).collect();
    let levels = ["学士", "硕士", "博士"];
    let first_level = |s: &str| levels.iter().filter_map(|l| s.find(l).map(|p| (p, *l))).min();
    // After 授予, what precedes the level is its discipline ("工学", "工商管理").
    let awarded = compact.match_indices("授予").find_map(|(p, w)| {
        let after = &compact[p + w.len()..];
        let (at, level) = first_level(after)?;
        let discipline = &after[..at];
        (discipline.chars().count() <= 8 && discipline.chars().all(is_han))
            .then(|| format!("{discipline}{level}"))
    });
    let degree = awarded.or_else(|| {
        let (at, level) = first_level(&compact)?;
        let before = &compact[..at];
        let discipline = CN_DISCIPLINES
            .iter()
            .find(|d| before.ends_with(*d))
            .copied()
            .unwrap_or("");
        Some(format!("{discipline}{level}"))
    })?;
    Some((format!("{degree}学位"), find_cn_field_of_study(text)))
}

/// Chinese characters before `end` in `s`, back to a boundary: punctuation, a digit, or one of `stops`.
fn cn_run_before<'a>(s: &'a str, end: usize, stops: &[&str]) -> &'a str {
    let head = &s[..end];
    let mut start = head
        .char_indices()
        .rev()
        .find(|&(_, c)| !is_han(c))
        .map_or(0, |(i, c)| i + c.len_utf8());
    for stop in stops {
        if let Some(p) = head[start..].rfind(stop) {
            start = start.max(start + p + stop.len());
        }
    }
    &head[start..]
}

/// The subject on a Chinese certificate: after "专业：", or before "专业" ("在北京大学物理学专业"). A label's value ends with its row; a sentence may wrap, so the rest is read with rows joined.
fn find_cn_field_of_study(text: &str) -> Option<String> {
    let labelled = text.lines().find_map(|line| {
        let row: String = line.chars().filter(|c| !c.is_whitespace()).collect();
        let (p, w) = ["专业：", "专业:"]
            .iter()
            .find_map(|w| row.find(w).map(|p| (p, *w)))?;
        let after = &row[p + w.len()..];
        let end = after.find(|c: char| !is_han(c)).unwrap_or(after.len());
        let field = &after[..end];
        Some((field.chars().count() >= 2).then(|| field.to_string()))
    });
    if let Some(field) = labelled {
        return field;
    }
    let compact: String = text.chars().filter(|c| !c.is_whitespace()).collect();
    let compact = compact.as_str();
    let p = compact.find("专业")?;
    let field = cn_run_before(compact, p, &["在", "大学", "学院", "于"]);
    (2..=20)
        .contains(&field.chars().count())
        .then(|| field.to_string())
}

/// The subject after a label ("Major: Computer Science"), when the degree's name doesn't hold it.
fn find_field_of_study(text: &str) -> Option<String> {
    text.lines().find_map(|line| {
        let folded = fold_label_text(line);
        let (p, len) = FIELD_OF_STUDY_LABELS.iter().find_map(|l| {
            crate::detect::word_positions(&folded, l)
                .next()
                .map(|p| (p, l.len()))
        })?;
        let after = unfolded_offset(line, &folded, p + len);
        let field = cut_phrase(
            line[after..].trim_start_matches([':', '：', ' ']),
            DEGREE_NAME_ENDS,
        );
        let n = field.split_whitespace().count();
        (n > 0 && n <= 8).then_some(field)
    })
}

/// The school: a short row naming a university, college or institute ("UNIVERSITY OF EXAMPLE"), or on a
/// Chinese certificate the name ending in 大学 or 学院.
fn find_institution(text: &str) -> Option<String> {
    let latin = text.lines().find_map(|line| {
        let folded = fold_label_text(line);
        let named = INSTITUTION_WORDS
            .iter()
            .any(|w| crate::detect::word_positions(&folded, w).next().is_some());
        let degree = DEGREE_NAME_STARTS
            .iter()
            .any(|w| crate::detect::word_positions(&folded, w).next().is_some());
        let name = line.trim().trim_end_matches(['.', ',', ':']);
        let n = name.split_whitespace().count();
        (named && !degree && n <= 8 && !name.contains(|c: char| c.is_ascii_digit())).then(|| name.to_string())
    });
    let cn_school = |s: &str| -> Option<String> {
        let compact: String = s.chars().filter(|c| !c.is_whitespace()).collect();
        // The longest name: a school within a university ("北京大学医学院") is named whole.
        ["大学", "学院"]
            .iter()
            .flat_map(|w| {
                compact
                    .match_indices(w)
                    .map(|(p, w)| p + w.len())
                    .collect::<Vec<_>>()
            })
            .map(|end| cn_run_before(&compact, end, &["在", "于", "授予"]))
            .filter(|name| (3..=20).contains(&name.chars().count()))
            .max_by_key(|name| name.chars().count())
            .map(str::to_string)
    };
    // Row by row first, so a heading above ("学士学位证书") isn't joined to the name; then across rows, for a
    // sentence that wraps inside it.
    latin
        .or_else(|| text.lines().find_map(cn_school))
        .or_else(|| cn_school(text))
}

/// A certificate's number, unless it is the holder's identity number: a valid Chinese resident ID number or
/// an Emirates ID number (hyphenated, or 15 digits starting `784` when OCR drops the hyphens) is never a
/// certificate's.
fn find_certificate_number(s: &str) -> Option<String> {
    let compact_emirates_id =
        |n: &str| n.len() == 15 && n.starts_with("784") && n.bytes().all(|c| c.is_ascii_digit());
    find_labelled_number(s)
        .filter(|n| !cn_resident_id_valid(n) && find_emirates_id(n).is_none() && !compact_emirates_id(n))
}

/// Where any known field label starts in a folded row: those of `LABELS`, places, names, boundaries,
/// identity numbers, and certificate numbers and award dates.
fn field_label_starts(folded: &str) -> Vec<usize> {
    LABELS
        .iter()
        .chain(PLACE_LABELS.iter())
        .chain(NAME_LABELS.iter())
        .flat_map(|(_, labels)| labels.iter())
        .chain(BOUNDARY_LABELS.iter())
        .chain(ID_NUMBER_LABELS.iter())
        .chain(CERTIFICATE_NUMBER_LABELS.iter())
        .chain(REFERENCE_NUMBER_LABELS.iter())
        .chain(AWARD_DATE_LABELS.iter())
        .flat_map(|l| label_positions(folded, l).collect::<Vec<_>>())
        .collect()
}

/// The first value `find` reads after one of `labels`: on the label's row up to the next field's label
/// ("Certificate No.   Passport No. E1234" holds no certificate number), or on the row below when that row
/// names no field of its own and the label is alone on its row. With another field's label on the row
/// ("Date of issue   Date awarded"), which value below is whose can't be told, so none is taken.
fn find_after_labels(text: &str, labels: &[&str], find: fn(&str) -> Option<String>) -> Option<String> {
    let lines: Vec<String> = text.lines().map(fold_label_text).collect();
    lines.iter().enumerate().find_map(|(i, line)| {
        let own: Vec<(usize, usize)> = labels
            .iter()
            .flat_map(|l| label_positions(line, l).map(move |p| (p, p + l.len())))
            .collect();
        let end = labels
            .iter()
            .filter_map(|l| label_positions(line, l).next().map(|p| p + l.len()))
            .max()?;
        // Labels of other fields: any known label not inside one of `labels`.
        let others: Vec<usize> = field_label_starts(line)
            .into_iter()
            .filter(|&p| !own.iter().any(|&(s, e)| (s..e).contains(&p)))
            .collect();
        let stop = others
            .iter()
            .copied()
            .filter(|&p| p >= end)
            .min()
            .unwrap_or(line.len());
        let value = find(&line[end..stop]);
        if !others.is_empty() {
            return value;
        }
        value.or_else(|| {
            lines
                .get(i + 1)
                .filter(|next| field_label_starts(next).is_empty())
                .and_then(|next| find(next))
        })
    })
}

/// Visa category and number of entries, printed after their labels: "CATEGORY L ENTRIES M(多)".
fn push_visa_fields(text: &str, push: &mut impl FnMut(&str, String, bool)) {
    let after = |labels: &[&str]| -> Option<String> {
        text.lines().find_map(|line| {
            let compact: String = line.split_whitespace().collect::<Vec<_>>().join(" ");
            let folded = fold_label_text(&compact);
            let end = labels
                .iter()
                .find_map(|l| label_positions(&folded, l).next().map(|p| p + l.len()))?;
            let word = compact
                .get(end..)?
                .trim_start_matches(|c: char| c.is_whitespace() || ":：".contains(c))
                .split_whitespace()
                .next()?;
            let code: String = word.chars().take_while(char::is_ascii_alphanumeric).collect();
            (1..=3).contains(&code.len()).then(|| code.to_uppercase())
        })
    };
    if let Some(category) = after(&["category", "签证种类"]) {
        push("visa_type", category, false);
    }
    if let Some(entries) = after(&["entries", "次 数", "次数"]) {
        push("entries", entries, false);
    }
}

/// An Emirates ID number, `784-YYYY-NNNNNNN-C`; verified when its Luhn check digit holds.
pub(crate) fn find_emirates_id(text: &str) -> Option<(String, bool)> {
    // Of several OCR passes, prefer a reading whose check digit holds.
    let candidates: Vec<(String, bool)> = text
        .split_whitespace()
        .filter_map(|w| {
            let parts: Vec<&str> = w.split('-').collect();
            let shape = [3, 4, 7, 1];
            let ok = parts.len() == 4
                && parts[0] == "784"
                && parts
                    .iter()
                    .zip(shape)
                    .all(|(p, n)| p.len() == n && p.chars().all(|c| c.is_ascii_digit()));
            ok.then(|| {
                let digits: String = parts.concat();
                let verified = luhn_valid(&digits);
                (w.to_string(), verified)
            })
        })
        .collect();
    candidates.iter().find(|c| c.1).or(candidates.first()).cloned()
}

/// The European Health Insurance Card numbers its fields the same in every language: 3 surname,
/// 4 given names, 5 date of birth, 6 personal number, 7 institution, 8 card number, 9 expiry. Each label
/// row (a tag starting the row, or several) has its values on the row below. Never verified.
fn push_ehic_fields(text: &str, push: &mut impl FnMut(&str, String, bool)) {
    let lines: Vec<&str> = text.lines().collect();
    // Tags on a row: "3. Name", "Vornamen 5. Geburtsdatum", "6 Numéro … 7 Numéro …".
    let tags = |line: &str| -> Vec<u8> {
        line.split_whitespace()
            .filter_map(|w| w.trim_end_matches('.').parse::<u8>().ok())
            .filter(|n| (3..=9).contains(n))
            .collect()
    };
    let has_label_word = |line: &str| line.chars().any(|c| c.is_alphabetic() && c.is_lowercase());
    let mut surname = None;
    let mut given = None;
    for (i, line) in lines.iter().enumerate() {
        let Some(next) = lines.get(i + 1) else { break };
        let folded = fold_label_text(line);
        let row_tags = tags(line);
        // Rows of labels have lowercase words; value rows are capitals and digits.
        if !has_label_word(line) || has_label_word(next) && !next.contains(" - ") {
            continue;
        }
        // The name up to a value beside it (a date): "DE LA CRUZ", "ERIKA 12/08/1964".
        let first_word = |s: &str| {
            let name = s.split(|c: char| c.is_ascii_digit()).next().unwrap_or("").trim();
            (name.chars().filter(|c| c.is_alphabetic()).count() >= 2
                && name
                    .chars()
                    .all(|c| (c.is_alphabetic() && !c.is_lowercase()) || " '-".contains(c)))
            .then(|| name.to_string())
        };
        if row_tags.first() == Some(&3) {
            surname = surname.or_else(|| first_word(next));
        }
        if row_tags.first() == Some(&4) || folded.contains("vornamen") || folded.contains("prenom") {
            given = given.or_else(|| first_word(next));
        }
        if row_tags.contains(&6) {
            // After a date of birth on the same row (tag 5 first), or first on the row.
            let rest = match row_tags.first() {
                Some(5) => next.split_once(char::is_whitespace).map_or("", |(_, r)| r),
                _ => next,
            };
            let number: String = if row_tags.contains(&7) {
                // Field 7 shares the row: the member number comes before the institution's number
                // and name ("A123456789 106415300 - AOK MUSTER"); one number alone is the institution's.
                let before = rest
                    .split(" - ")
                    .next()
                    .unwrap_or(rest)
                    .trim_end_matches(['-', ' ']);
                let words: Vec<&str> = before.split_whitespace().collect();
                if words.len() >= 2 {
                    words[0].to_string()
                } else {
                    String::new()
                }
            } else {
                // One identifier ("A123456789"), or digits in groups ("2 45 12 75 033 057 23").
                let words: Vec<&str> = rest.split_whitespace().collect();
                match words.first() {
                    Some(w) if w.chars().any(|c| c.is_ascii_alphabetic()) => w.to_string(),
                    _ => words
                        .iter()
                        .take_while(|w| w.chars().all(|c| c.is_ascii_digit()))
                        .copied()
                        .collect(),
                }
            };
            if number.len() >= 5 && number.chars().any(|c| c.is_ascii_digit()) {
                push("member_number", number, false);
            }
        }
        if row_tags.contains(&7) {
            if let Some((_, insurer)) = next.split_once(" - ").or_else(|| next.split_once("- ")) {
                let insurer = insurer.trim();
                if insurer.chars().any(char::is_alphabetic) {
                    push("insurer", insurer.to_string(), false);
                }
            }
        }
    }
    if let (Some(given), Some(surname)) = (given, surname) {
        push("insured_name", format!("{given} {surname}"), false);
    }
}

/// Driving licences in the EU/EEA and UK layout print no words, only field numbers: `3.` date (and
/// place) of birth, `4a.` date of issue, `4b.` date of expiry, `5.` licence number. A tag counts when it
/// ends in a dot or starts the line; its value runs to the next tag. Never verified.
fn push_numbered_licence_fields(text: &str, push: &mut impl FnMut(&str, String, bool)) {
    let is_tag = |w: &str| {
        let t = w.trim_end_matches('.');
        (1..=2).contains(&t.len())
            && t.starts_with(|c: char| c.is_ascii_digit())
            && t.chars().skip(1).all(|c| ('a'..='d').contains(&c))
    };
    for line in text.lines() {
        let line = line.to_lowercase();
        let words: Vec<&str> = line.split_whitespace().collect();
        for (i, word) in words.iter().enumerate() {
            if !is_tag(word) || !(word.ends_with('.') || i == 0) {
                continue;
            }
            let value: Vec<&str> = words[i + 1..]
                .iter()
                .take_while(|w| !(is_tag(w) && w.ends_with('.')))
                .copied()
                .collect();
            let value = value.join(" ");
            match word.trim_end_matches('.') {
                "3" => push("date_of_birth", find_date(&value).unwrap_or_default(), false),
                "4a" => push("issue_date", find_date(&value).unwrap_or_default(), false),
                "4b" => push("expiry_date", find_date(&value).unwrap_or_default(), false),
                "5" => push(
                    "document_number",
                    find_labelled_number(&value).unwrap_or_default(),
                    false,
                ),
                _ => {}
            }
        }
    }
}

/// First `D[D] sep M[M] sep YYYY` date (sep: - . / or space, or the `|` OCR makes of a slash), as ISO. Day first unless the
/// second number can only be a day (e.g. US 10/15/2027). Impossible dates are skipped.
/// Falls back to a date with a month name (`find_month_name_date`).
fn find_date(s: &str) -> Option<String> {
    find_numeric_date(s).or_else(|| find_month_name_date(s))
}

/// `D[D] MON YYYY` with an English month abbreviation, as on passports: "27 MAY 1993". The month may
/// follow its number and a slash ("12 10月/OCT 2022" on Chinese passports, which OCR also reads as
/// "10F/OCT"), and OCR may read its O as a zero ("0CT"). Case is ignored.
fn find_month_name_date(s: &str) -> Option<String> {
    find_spaced_month_date(s).or_else(|| s.split_whitespace().find_map(compact_month_date))
}

/// English month number for a name or its abbreviation ("oct", "sept", "october"), ignoring case and a
/// final dot; OCR's zero for O is read as O. Not any word that starts like one ("marchand").
fn month_number(word: &str) -> Option<u8> {
    const MONTHS: [&str; 12] = [
        "january",
        "february",
        "march",
        "april",
        "may",
        "june",
        "july",
        "august",
        "september",
        "october",
        "november",
        "december",
    ];
    let name: String = word
        .trim_end_matches('.')
        .chars()
        .map(|c| if c == '0' { 'o' } else { c.to_ascii_lowercase() })
        .collect();
    MONTHS
        .iter()
        .position(|m| *m == name || (name.len() >= 3 && name.len() <= 4 && m.starts_with(&name)))
        .map(|i| i as u8 + 1)
}

/// `DDMONYYYY` in one word, as on Chinese visas: "09DEC2011".
fn compact_month_date(word: &str) -> Option<String> {
    let w = word.trim_matches(|c: char| !c.is_ascii_alphanumeric());
    let day_len = w.chars().take_while(char::is_ascii_digit).count();
    let rest = &w[day_len..];
    let name_len = rest.chars().take_while(char::is_ascii_alphabetic).count();
    let (name, year) = rest.split_at(name_len);
    if !(1..=2).contains(&day_len)
        || name_len != 3
        || year.len() != 4
        || !year.chars().all(|c| c.is_ascii_digit())
    {
        return None;
    }
    Date::new(
        year.parse().ok()?,
        month_number(name)?,
        w[..day_len].parse().ok()?,
    )
    .map(|d| d.to_string())
}

fn find_spaced_month_date(s: &str) -> Option<String> {
    let words: Vec<&str> = s.split_whitespace().collect();
    words.windows(3).find_map(|w| {
        // A label's colon may be stuck to the day ("Date of issue:03", "签发日期：03").
        let day = w[0].rsplit(|c: char| !c.is_ascii_digit()).next()?;
        let day: u8 = day.parse().ok().filter(|_| (1..=2).contains(&day.len()))?;
        let month = month_number(w[1].rsplit(['/', '／']).next()?)?;
        let year = w[2].trim_end_matches(|c: char| !c.is_ascii_digit());
        let year: i32 = year.parse().ok().filter(|_| year.len() == 4)?;
        Date::new(year, month, day).map(|d| d.to_string())
    })
}

fn find_numeric_date(s: &str) -> Option<String> {
    let b = s.as_bytes();
    let digits = |i: usize| {
        b.get(i..)
            .map_or(0, |r| r.iter().take_while(|c| c.is_ascii_digit()).count())
    };
    let sep = |i: usize| b.get(i).is_some_and(|c| b"-./ |".contains(c));
    let starts = (0..b.len()).filter(|&i| b[i].is_ascii_digit() && (i == 0 || !b[i - 1].is_ascii_digit()));
    starts.into_iter().find_map(|i| {
        let (n1, j) = (digits(i), i + digits(i));
        let (n2, k) = (digits(j + 1), j + 1 + digits(j + 1));
        if !(1..=2).contains(&n1) || !sep(j) || !(1..=2).contains(&n2) || !sep(k) || digits(k + 1) != 4 {
            return None;
        }
        let (a, m): (u8, u8) = (s[i..j].parse().ok()?, s[j + 1..k].parse().ok()?);
        let year: i32 = s[k + 1..k + 5].parse().ok()?;
        let (day, month) = if m > 12 { (m, a) } else { (a, m) };
        Date::new(year, month, day).map(|d| d.to_string())
    })
}

/// First word with at least 5 letters/digits including a digit, e.g. "1234567" in "No. 1234567".
/// A token that is only a date, day or year first: three groups of digits ("27/09/1997", "2027-09-26").
fn is_whole_date(w: &str) -> bool {
    let groups: Vec<&str> = w.split(['/', '-', '.']).collect();
    groups.len() == 3
        && groups
            .iter()
            .all(|g| !g.is_empty() && g.chars().all(|c| c.is_ascii_digit()))
}

/// A slash or hyphen may join its parts ("9999999/A" on Abu Dhabi licences), but a date is not a number.
fn find_labelled_number(s: &str) -> Option<String> {
    s.split_whitespace()
        .map(|w| w.trim_matches(|c: char| !c.is_ascii_alphanumeric()))
        .find(|w| {
            w.len() >= 5
                && w.chars()
                    .all(|c| c.is_ascii_alphanumeric() || c == '/' || c == '-')
                && !w.contains("//")
                && !w.contains("--")
                && w.chars().any(|c| c.is_ascii_digit())
                && !is_whole_date(w)
        })
        .map(str::to_uppercase)
}

/// First whole-token Chinese resident ID number (17 digits and a check digit or `X`) with a valid
/// MOD 11-2 check character and a real birth date (digits 7..14, `YYYYMMDD`) not after `today`.
/// Returns the number (with an uppercase `X`) and the birth date.
pub(crate) fn find_cn_resident_id(text: &str, today: Date) -> Option<(String, Date)> {
    let b = text.as_bytes();
    let starts = (0..b.len()).filter(|&i| b[i].is_ascii_digit() && (i == 0 || !b[i - 1].is_ascii_digit()));
    starts.into_iter().find_map(|i| {
        let digits = b[i..].iter().take_while(|c| c.is_ascii_digit()).count();
        let end = match digits {
            18 => i + 18,
            17 if matches!(b.get(i + 17), Some(b'X' | b'x')) => i + 18,
            _ => return None,
        };
        // Whole tokens only: a checksum-valid stretch inside a longer run of letters and digits
        // ("…1233X", "AB1101…") is not an ID number.
        let inside_token =
            (i > 0 && b[i - 1].is_ascii_alphanumeric()) || b.get(end).is_some_and(u8::is_ascii_alphanumeric);
        if inside_token {
            return None;
        }
        let number = text[i..end].to_ascii_uppercase();
        if !cn_resident_id_valid(&number) {
            return None;
        }
        let birth = Date::new(
            number[6..10].parse().ok()?,
            number[10..12].parse().ok()?,
            number[12..14].parse().ok()?,
        )?;
        (birth <= today).then_some((number, birth))
    })
}

/// A resident ID number printed after a Chinese driving licence's number label 证号 on the same line. The
/// "证号" inside "身份证号码" (an ID card's caption) is not that label.
fn find_cn_licence_number(text: &str, today: Date) -> Option<(String, Date)> {
    text.lines().find_map(|line| {
        line.match_indices("证号")
            .filter(|(p, _)| !line[..*p].ends_with("身份"))
            .find_map(|(p, label)| find_cn_resident_id(&line[p + label.len()..], today))
    })
}

/// Labels printed on Chinese documents. A name never runs into one of them.
const CN_LABELS: &[&str] = &[
    "性别",
    "性別",
    "民族",
    "出生",
    "住址",
    "公民身份号码",
    "国籍",
    "签发机关",
    "有效期限",
];

/// Common two-character Chinese surnames. Any other name takes its first character as the surname.
const CN_COMPOUND_SURNAMES: &[&str] = &[
    "欧阳", "司马", "上官", "诸葛", "东方", "皇甫", "尉迟", "公孙", "慕容", "长孙", "宇文", "司徒", "司空",
    "夏侯", "轩辕", "令狐", "钟离", "独孤", "南宫", "西门", "端木", "百里", "呼延", "澹台", "公羊", "赫连",
    "第五", "闻人", "申屠", "太史", "拓跋", "鲜于", "万俟", "濮阳", "左丘", "东郭", "梁丘", "乐正", "仲孙",
];

fn is_han(c: char) -> bool {
    matches!(c, '\u{4E00}'..='\u{9FFF}' | '\u{3400}'..='\u{4DBF}' | '\u{20000}'..='\u{2EBEF}')
}

/// The name after a "姓名" label, on the same line or alone on the next. OCR may space out the characters
/// and keep an English label ("姓名 Name 张 三"). Han characters only, with the middle dot of transliterated
/// names (OCR reads it as one of several dots); two to twenty characters, ending before any other label.
fn find_cn_name(text: &str) -> Option<String> {
    let lines: Vec<String> = text
        .lines()
        .map(|l| {
            l.chars()
                .filter(|c| !c.is_whitespace())
                .map(|c| {
                    if matches!(c, '•' | '・' | '‧' | '∙' | '･') {
                        '·'
                    } else {
                        c
                    }
                })
                .collect()
        })
        .collect();
    let take = |s: &str| -> Option<String> {
        let end = CN_LABELS
            .iter()
            .filter_map(|l| s.find(l))
            .min()
            .unwrap_or(s.len());
        let name: String = s[..end].chars().take_while(|&c| is_han(c) || c == '·').collect();
        let name = name.trim_matches('·');
        (2..=20)
            .contains(&name.chars().filter(|&c| is_han(c)).count())
            .then(|| name.to_string())
    };
    lines.iter().enumerate().find_map(|(i, line)| {
        let p = line.find("姓名")?;
        let after = line[p + "姓名".len()..]
            .trim_start_matches(|c: char| c.is_ascii_alphabetic() || matches!(c, ':' | '：' | '/'));
        if !after.is_empty() {
            return take(after);
        }
        // Alone on the next line: the whole line is the name.
        let next = lines.get(i + 1)?;
        take(next).filter(|name| name.chars().count() == next.chars().count())
    })
}

/// Surname and given names of a Chinese name. A transliterated name with a middle dot ("买买提·艾力") has no
/// surname to split off, so it is all given names.
fn split_cn_name(name: &str) -> (Option<String>, String) {
    if name.contains('·') {
        return (None, name.to_string());
    }
    let surname_len = match CN_COMPOUND_SURNAMES.iter().find(|s| name.starts_with(*s)) {
        Some(s) if name.chars().count() > 2 => s.chars().count(),
        _ => 1,
    };
    let split = name
        .char_indices()
        .nth(surname_len)
        .map_or(name.len(), |(i, _)| i);
    (Some(name[..split].to_string()), name[split..].to_string())
}

/// `YYYY.MM.DD` at the start of `s` (not followed by another digit), and the rest of `s`.
fn parse_dotted_date(s: &str) -> Option<(Date, &str)> {
    let b = s.as_bytes();
    let shape = b.len() >= 10
        && b[4] == b'.'
        && b[7] == b'.'
        && [0, 1, 2, 3, 5, 6, 8, 9].iter().all(|&j| b[j].is_ascii_digit())
        && !b.get(10).is_some_and(u8::is_ascii_digit);
    if !shape {
        return None;
    }
    let date = Date::new(
        s[0..4].parse().ok()?,
        s[5..7].parse().ok()?,
        s[8..10].parse().ok()?,
    )?;
    Some((date, &s[10..]))
}

/// Validity period as printed on the back of a Chinese resident ID card:
/// `YYYY.MM.DD-YYYY.MM.DD` (dash, en dash or em dash, optional spaces). The end may be text
/// ("long-term"), in which case only the start is returned.
fn find_validity_period(text: &str) -> Option<(Date, Option<Date>)> {
    let b = text.as_bytes();
    let starts = (0..b.len()).filter(|&i| b[i].is_ascii_digit() && (i == 0 || !b[i - 1].is_ascii_digit()));
    starts.into_iter().find_map(|i| {
        let (issue, rest) = parse_dotted_date(&text[i..])?;
        let rest = rest.trim_start().strip_prefix(['-', '–', '—'])?.trim_start();
        Some((issue, parse_dotted_date(rest).map(|(expiry, _)| expiry)))
    })
}

fn find_iban(text: &str) -> Option<String> {
    // Whole candidates only: an IBAN is either one word or a first group followed by
    // groups of up to 4 characters. Never trim a failing number into a passing one.
    for line in text.lines() {
        let upper = line.to_uppercase();
        let words: Vec<&str> = upper
            .split(|c: char| !c.is_ascii_alphanumeric())
            .filter(|w| !w.is_empty())
            .collect();
        for (i, word) in words.iter().enumerate() {
            let b = word.as_bytes();
            if b.len() < 4
                || !b[..2].iter().all(u8::is_ascii_alphabetic)
                || !b[2..4].iter().all(u8::is_ascii_digit)
            {
                continue;
            }
            let candidate = if word.len() > 4 {
                word.to_string()
            } else if let Some(expected) = iban_length(&word[..2]) {
                // Known country: take whole groups up to the registry length. A group that would
                // overshoot means the number is wrong, and it is never trimmed.
                let mut candidate = String::new();
                for w in std::iter::once(word).chain(&words[i + 1..]) {
                    if candidate.len() >= expected || w.len() > 4 {
                        break;
                    }
                    candidate.push_str(w);
                }
                candidate
            } else {
                // Unknown country: only the last group may be shorter than 4, so stop after it.
                let mut full = true;
                let groups = words[i + 1..].iter().take_while(|w| {
                    let take = full && w.len() <= 4;
                    full = w.len() == 4;
                    take
                });
                std::iter::once(*word).chain(groups.copied()).collect()
            };
            if iban_valid(&candidate) {
                return Some(candidate);
            }
        }
    }
    None
}

pub(crate) fn find_card_number(text: &str) -> Option<String> {
    // Whole digit runs only (spaces/dashes between groups allowed): trimming digits off a
    // number that fails Luhn could otherwise produce a different number that passes.
    text.split(|c: char| !(c.is_ascii_digit() || c == ' ' || c == '-'))
        .flat_map(|run| run.split("  "))
        .map(|run| normalize(FieldKind::CardNumber, run))
        .find(|n| (12..=19).contains(&n.len()) && luhn_valid(n))
}

fn find_month_year(text: &str) -> Option<String> {
    let b = text.as_bytes();
    (0..b.len().saturating_sub(4)).find_map(|i| {
        let w = &b[i..i + 5];
        if w[2] != b'/' || ![0, 1, 3, 4].iter().all(|&j| w[j].is_ascii_digit()) {
            return None;
        }
        let month = (w[0] - b'0') * 10 + (w[1] - b'0');
        // Avoid matching inside full dates like 01/02/2030.
        let part_of_date = |c: &u8| c.is_ascii_digit() || *c == b'/';
        let embedded = b.get(i + 5).is_some_and(part_of_date) || (i > 0 && part_of_date(&b[i - 1]));
        ((1..=12).contains(&month) && !embedded).then(|| String::from_utf8_lossy(w).into_owned())
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn today() -> Date {
        Date::new(2026, 1, 1).unwrap()
    }

    /// The data page of a Chinese passport as the app's two OCR passes read it (synthetic values): the
    /// Latin pass garbles the Chinese, the Chinese pass reads it.
    #[test]
    fn chinese_passport_issue_date_and_places() {
        let latin = "I HB A / Place of birth H 1H /Date of issue\n\
                     LA/HANGZHOU 03 04F/APR 2021\n\
                     & Ju /Place of issue F1 3291 / Date of expiry\n\
                     Ãą5F 02 04Л/AРR 2031 1234567890\n\
                     BERLIN\n\
                     E R U X / Authority";
        let chinese = "出生地点／Place of birth 签发日期/Date of issue\n\
                       杭州/HANGZHOU 03 4月/APR 2021\n\
                       签发地点/Place of issuc 有效期至/Date ofexpiry\n\
                       柏林 02 4月/APR 2031 1234567890\n\
                       BERLIN\n\
                       签发机关/Authority";
        for ocr in [latin, chinese, &format!("{latin}\n{chinese}")] {
            let s = suggest_fields(DocumentType::Passport, ocr, today());
            let get = |k: &str| s.iter().find(|x| x.key == k).map(|x| x.value.clone());
            assert_eq!(get("issue_date").as_deref(), Some("2021-04-03"), "{ocr}");
            assert_eq!(get("place_of_birth").as_deref(), Some("HANGZHOU"), "{ocr}");
            assert_eq!(get("place_of_issue").as_deref(), Some("BERLIN"), "{ocr}");
        }
    }

    #[test]
    fn place_on_the_label_row_and_authority_boundary() {
        let s = suggest_fields(
            DocumentType::Passport,
            "Place of birth: Hangzhou\nPlace of issue: Berlin Date of issue 03 APR 2021",
            today(),
        );
        let get = |k: &str| s.iter().find(|x| x.key == k).map(|x| x.value.clone());
        assert_eq!(get("place_of_birth").as_deref(), Some("Hangzhou"));
        assert_eq!(get("place_of_issue").as_deref(), Some("Berlin"));
        assert_eq!(get("issue_date").as_deref(), Some("2021-04-03"));

        let s = suggest_fields(
            DocumentType::Passport,
            "出生地点/Place of birth: Montréal\n签发地点/Place of issue\nMÜNCHEN",
            today(),
        );
        let get = |k: &str| s.iter().find(|x| x.key == k).map(|x| x.value.clone());
        assert_eq!(get("place_of_birth").as_deref(), Some("Montréal"));
        assert_eq!(get("place_of_issue").as_deref(), Some("MÜNCHEN"));

        let s = suggest_fields(
            DocumentType::Passport,
            "签发地点/Place of issue\n柏林\n签发机关/AUTHORITY",
            today(),
        );
        assert!(!s.iter().any(|x| x.key == "place_of_issue"), "{s:?}");
    }

    #[test]
    fn review_edge_cases() {
        let get = |t: DocumentType, ocr: &str, k: &str| {
            suggest_fields(t, ocr, today())
                .into_iter()
                .find(|x| x.key == k)
                .map(|x| x.value)
        };
        // An accented value after a full-width colon doesn't break the sex lookup.
        assert_eq!(get(DocumentType::Passport, "Sex：Féminin", "sex"), None);
        assert_eq!(
            get(DocumentType::Passport, "Sexe：F", "sex").as_deref(),
            Some("F")
        );
        // On a visa, "Passport No." is the holder's passport.
        let visa = "Passport No. E12345678";
        assert_eq!(
            get(DocumentType::Visa, visa, "passport_number").as_deref(),
            Some("E12345678")
        );
        assert_eq!(get(DocumentType::Visa, visa, "document_number"), None);
        assert_eq!(
            get(DocumentType::Passport, visa, "document_number").as_deref(),
            Some("E12345678")
        );
        // Labels repeated beside their values win over the header's order.
        let ocr = "Date of Birth   Expiry Date\nExpiry Date 15-10-2027   Date of Birth 01-02-1990";
        assert_eq!(
            get(DocumentType::DrivingLicence, ocr, "date_of_birth").as_deref(),
            Some("1990-02-01")
        );
        // A blank surname: the next label is not its value.
        assert_eq!(
            get(DocumentType::Passport, "Surname\nGiven Names\nANNA", "surname"),
            None
        );
        // An inline bilingual place.
        assert_eq!(
            get(
                DocumentType::Passport,
                "Place of birth: 上海/SHANGHAI",
                "place_of_birth"
            )
            .as_deref(),
            Some("SHANGHAI")
        );
        // A checksum-valid Emirates ID wins over a misread one from another OCR pass.
        let id = "784-1990-1234567-1\n784-1990-1234567-6";
        let valid = ["784-1990-1234567-1", "784-1990-1234567-6"]
            .into_iter()
            .find(|n| crate::validate::luhn_valid(&n.replace('-', "")))
            .unwrap();
        assert_eq!(
            get(DocumentType::NationalId, id, "document_number").as_deref(),
            Some(valid)
        );
        // A date beside its own label wins over pairing a following row.
        let ocr = "Date of Birth 01-02-1990 Expiry Date 15-10-2027\n03-04-2000 05-06-2030";
        assert_eq!(
            get(DocumentType::DrivingLicence, ocr, "date_of_birth").as_deref(),
            Some("1990-02-01")
        );
        // "naam" is not the end of "Voornaam".
        let ocr = "Voornaam: ANNA\nAchternaam: DE VRIES";
        assert_eq!(
            get(DocumentType::Passport, ocr, "surname").as_deref(),
            Some("DE VRIES")
        );
        let ocr = "Surname: DOE Given Names: JANE";
        assert_eq!(
            get(DocumentType::Passport, ocr, "surname").as_deref(),
            Some("DOE")
        );
        assert_eq!(
            get(DocumentType::Passport, ocr, "given_names").as_deref(),
            Some("JANE")
        );
        assert_eq!(
            get(
                DocumentType::Passport,
                "Place of birth: 上海/Shanghai",
                "place_of_birth"
            )
            .as_deref(),
            Some("Shanghai")
        );
        assert_eq!(get(DocumentType::Passport, "Sex: M / F", "sex"), None);
        assert_eq!(
            get(DocumentType::Visa, "Category: L", "visa_type").as_deref(),
            Some("L")
        );
        assert_eq!(
            get(DocumentType::Visa, "Entries： M", "entries").as_deref(),
            Some("M")
        );
        let ehic = "6. Kennnummer 7. Kennnummer des Trägers\n106415300 - AOK MUSTER";
        assert_eq!(get(DocumentType::InsuranceCard, ehic, "member_number"), None);
        assert_eq!(
            get(DocumentType::InsuranceCard, ehic, "insurer").as_deref(),
            Some("AOK MUSTER")
        );
        let ehic = "6. Persönliche Kennnummer\nA123456789";
        assert_eq!(
            get(DocumentType::InsuranceCard, ehic, "member_number").as_deref(),
            Some("A123456789")
        );
        // Multi-word EHIC names.
        let ehic = "3 Nom\nDE LA CRUZ\n4 Prénom\nMARIA ELENA";
        assert_eq!(
            get(DocumentType::InsuranceCard, ehic, "insured_name").as_deref(),
            Some("MARIA ELENA DE LA CRUZ")
        );
    }

    #[test]
    fn labelled_numbers_with_a_suffix_but_not_dates() {
        assert_eq!(
            find_labelled_number("No. 9999999/A").as_deref(),
            Some("9999999/A")
        );
        assert_eq!(find_labelled_number("No. 27/09/1997"), None);
        assert_eq!(find_labelled_number("No. 12-34567"), Some("12-34567".into()));
        assert_eq!(
            find_labelled_number("No. 2027-09-26 X1234567").as_deref(),
            Some("X1234567")
        );
        assert_eq!(
            find_labelled_number("No. AB12-03-2024").as_deref(),
            Some("AB12-03-2024")
        );
    }

    #[test]
    fn month_name_dates() {
        assert_eq!(find_date("27 MAY 1993").as_deref(), Some("1993-05-27"));
        assert_eq!(find_date("12 10月/OCT 2022").as_deref(), Some("2022-10-12"));
        assert_eq!(find_date("12 10F/0CT 2022").as_deref(), Some("2022-10-12"));
        assert_eq!(find_date("1 September 2030").as_deref(), Some("2030-09-01"));
        assert_eq!(find_date("31 FEB 2030"), None);
        assert_eq!(
            find_date("02 04Л/0СТ 2031"),
            None,
            "Cyrillic letters are not a month"
        );
        assert_eq!(find_date("MAY 1993"), None);
        assert_eq!(find_date("12 MARCHAND 2022"), None);
        assert_eq!(
            find_date("Date of issue:03 APR 2021").as_deref(),
            Some("2021-04-03")
        );
        assert_eq!(find_date("签发日期：03 APR 2021.").as_deref(), Some("2021-04-03"));
        assert_eq!(find_date("3 Sept. 2024").as_deref(), Some("2024-09-03"));
    }

    #[test]
    fn passport_suggestions_from_mrz() {
        let ocr =
            "P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<<<<\nL898902C36UTO7408122F1204159ZE184226B<<<<<10";
        let s = suggest_fields(DocumentType::Passport, ocr, today());
        let get = |k: &str| s.iter().find(|x| x.key == k).cloned().unwrap();
        assert_eq!(get("document_number").value, "L898902C3");
        assert!(get("document_number").verified);
        assert!(!get("surname").verified);
        assert_eq!(get("date_of_birth").value, "1974-08-12");
        assert_eq!(get("expiry_date").value, "2012-04-15");
        assert!(get("mrz").verified);
    }

    #[test]
    fn bank_card_suggestions() {
        let ocr = "SYNTHETIC BANK\n4111 1111 1111 1111\nVALID THRU 07/31\nIBAN DE89 3704 0044 0532 0130 00\n";
        let s = suggest_fields(DocumentType::BankCard, ocr, today());
        let get = |k: &str| s.iter().find(|x| x.key == k).cloned();
        assert_eq!(get("card_number").unwrap().value, "4111111111111111");
        assert_eq!(get("iban").unwrap().value, "DE89370400440532013000");
        let exp = get("card_expiry").unwrap();
        assert_eq!(exp.value, "07/31");
        assert!(!exp.verified);
    }

    #[test]
    fn iban_failing_checksum_is_not_trimmed_into_a_valid_one() {
        assert_eq!(find_iban("DE893704004405320130001"), None);
        assert_eq!(find_iban("IBAN DE89 3704 0044 0532 0130 001"), None);
        assert_eq!(
            find_iban("IBAN: DE89370400440532013000"),
            Some("DE89370400440532013000".into())
        );
        assert_eq!(
            find_iban("IBAN AT61 1904 3002 3457 3201 BIC BKAUATWW"),
            Some("AT611904300234573201".into())
        );
        assert_eq!(
            find_iban("IBAN AT61 1904 3002 3457 32 011 BIC"),
            None,
            "overshooting a group is not trimmed"
        );
        assert_eq!(
            find_iban("iban de89 3704 0044 0532 0130 00 bic deutdeff"),
            Some("DE89370400440532013000".into())
        );
    }

    #[test]
    fn card_number_failing_luhn_is_not_trimmed_into_a_valid_one() {
        assert_eq!(find_card_number("4111111111111112"), None);
        assert_eq!(
            find_card_number("Card 4111-1111-1111-1111 exp"),
            Some("4111111111111111".into())
        );
    }

    #[test]
    fn labelled_values_without_mrz() {
        // Layout of a UAE driving licence front (synthetic values).
        let ocr = "Driving License\nLicense No. 1234567\nName SAM SAMPLE\nDate of Birth 01-02-1990 xx\nIssue Date 16-10-2025\nzz Expiry Date 15-10-2027 yy\nPlace of Issue Abu Dhabi";
        let s = suggest_fields(DocumentType::DrivingLicence, ocr, today());
        let get = |k: &str| s.iter().find(|x| x.key == k).cloned().unwrap();
        assert_eq!(get("document_number").value, "1234567");
        assert_eq!(get("date_of_birth").value, "1990-02-01");
        assert_eq!(get("issue_date").value, "2025-10-16");
        assert_eq!(get("expiry_date").value, "2027-10-15");
        assert_eq!(get("surname").value, "SAMPLE");
        assert_eq!(get("given_names").value, "SAM");
        assert!(
            s.iter().all(|x| !x.verified),
            "labelled values have no check digits"
        );
    }

    fn names(document_type: DocumentType, ocr: &str) -> (Option<String>, Option<String>) {
        let s = suggest_fields(document_type, ocr, today());
        let get = |k: &str| s.iter().find(|x| x.key == k).map(|x| x.value.clone());
        (get("surname"), get("given_names"))
    }

    fn name(surname: &str, given: &str) -> (Option<String>, Option<String>) {
        (Some(surname.into()), Some(given.into()))
    }

    #[test]
    fn whole_name_on_uae_licences() {
        use DocumentType::DrivingLicence as D;
        // Label and name on one row, with the Arabic label and name beside it (synthetic names).
        let same_row =
            "Driving License\nLicense No. 1234567\nName SAMI KHALID AL SAMPLE الاسم سامي خالد\nNationality";
        assert_eq!(names(D, same_row), name("AL SAMPLE", "SAMI KHALID"));
        // "Name:" with the value in title case, and a label after it on the same row.
        let colon = "Name: Sami Khalid Bin Sample Date of Birth: 01/02/1990";
        assert_eq!(names(D, colon), name("Bin Sample", "Sami Khalid"));
        // The label on its own row (with its Arabic translation), the Arabic name, then the English one.
        let row_above =
            "License No. 1234567\nName الاسم\nسامي خالد السامبل\nSAMI KHALID AL-SAMPLE\nNationality";
        assert_eq!(names(D, row_above), name("AL-SAMPLE", "SAMI KHALID"));
        let row_above_plain = "Name\nSAMI KHALID SAMPLE\nDate of Birth 01-02-1990";
        assert_eq!(names(D, row_above_plain), name("SAMPLE", "SAMI KHALID"));
        // The Arabic label first, the English name on the row below.
        let arabic_label = "الاسم\nSAMI SAMPLE\nNationality";
        assert_eq!(names(D, arabic_label), name("SAMPLE", "SAMI"));
        // The Arabic rows before the English ones: the English name still wins.
        let arabic_first = "الاسم سامي السامبل\nName SAMI AL SAMPLE";
        assert_eq!(names(D, arabic_first), name("AL SAMPLE", "SAMI"));
        // Another field's label on the name's row ends the name.
        let label_after = "Name: Sami Sample Nationality: United Arab Emirates";
        assert_eq!(names(D, label_after), name("Sample", "Sami"));
        // A row of labels (OCR may garble one, here "Sex") holds no name.
        assert_eq!(names(D, "Name Dron Nationality\nAddress"), (None, None));
        // Typographic apostrophes stay part of the name.
        assert_eq!(names(D, "Name: Sami O’Sample"), name("O’Sample", "Sami"));
        // A number below an empty label row is not a name, even with letters after it.
        assert_eq!(names(D, "Name\n784-1234-1134567-AE"), (None, None));
        // One word: a given name only.
        assert_eq!(names(D, "Name SAMI\nNationality"), (None, Some("SAMI".into())));
        // An empty label followed on its row by another field's label: the row below is that field's value.
        assert_eq!(names(D, "Name Place of Birth\nABU DHABI"), (None, None));
        // An Arabic label of another field below an empty "Name" row ends the search.
        assert_eq!(names(D, "Name\nالجنسية\nUnited States"), (None, None));
        // An Arabic value after a label on the name's row: the name before it stands.
        assert_eq!(
            names(D, "Name: SAMI SAMPLE Nationality: الإمارات"),
            name("SAMPLE", "SAMI")
        );
        // An Arabic label after the label row's labels is still a row of labels.
        assert_eq!(names(D, "Name Sex Nationality الجنسية\nAddress"), (None, None));
        // Tabs and non-breaking spaces between the words keep the whole name.
        assert_eq!(names(D, "Name: SAMI\tSAMPLE"), name("SAMPLE", "SAMI"));
        assert_eq!(
            names(D, "Name SAMI\u{a0}KHALID SAMPLE"),
            name("SAMPLE", "SAMI KHALID")
        );
    }

    #[test]
    fn whole_name_label_does_not_fire_where_wrong() {
        use DocumentType::*;
        let none = (None, None);
        // Not a name label at all, or another field's name.
        for ocr in [
            "Cardholder Name SAMI SAMPLE",
            "Bank Name SAMPLE BANK",
            "Mother's name SAMIRA SAMPLE",
            "Name of father KHALID SAMPLE",
            "Name(s) SAMI",
            "Name\nNationality\nUnited Arab Emirates",
            "Name\nLicense No. 1234567",
            // An Arabic-only name: the fields hold Latin names.
            "الاسم سامي السامبل",
            "Name الاسم\nسامي السامبل\nLicense No. 1234567",
        ] {
            assert_eq!(names(DrivingLicence, ocr), none, "{ocr}");
        }
        // Specific labels win, and so does a "Name / Surname" row's surname label.
        assert_eq!(
            names(
                DrivingLicence,
                "Surname: SAMPLE\nGiven names: SAMI\nName SOMEONE ELSE"
            ),
            name("SAMPLE", "SAMI")
        );
        assert_eq!(
            names(ResidencePermit, "Name / Surname\nSAMPLE\nGiven names\nSAMI"),
            name("SAMPLE", "SAMI")
        );
        // A document with surname or given-name labels is never read as a whole name, even when those
        // labels' values can't be read (German "Name" is the surname).
        assert_eq!(names(DrivingLicence, "Surname SAMPLE\nName SOMEONE ELSE"), none);
        assert_eq!(names(ResidencePermit, "Name / Surname / Nom\nSAMPLE"), none);
        assert_eq!(
            names(
                NationalId,
                "Name\nSAMPLE\nVornamen / Given names / Prénoms\n12345"
            ),
            none
        );
        // Documents with an MRZ, or without name fields, aren't read.
        assert_eq!(names(Passport, "Name SAMI SAMPLE"), none);
        assert_eq!(names(Visa, "Name SAMI SAMPLE"), none);
    }

    #[test]
    fn whole_name_split() {
        let split = split_full_name;
        assert_eq!(
            split("Abdullah Ali Al Cadi"),
            ("Al Cadi".into(), "Abdullah Ali".into())
        );
        assert_eq!(split("Sami bin Sample"), ("bin Sample".into(), "Sami".into()));
        assert_eq!(split("Sami Al-Sample"), ("Al-Sample".into(), "Sami".into()));
        assert_eq!(
            split("Sami Khalid Sample"),
            ("Sample".into(), "Sami Khalid".into())
        );
        // A particle is not taken when no given name would be left.
        assert_eq!(split("Al Sample"), ("Sample".into(), "Al".into()));
        assert_eq!(split("Sami"), (String::new(), "Sami".into()));
    }

    #[test]
    fn labelled_value_on_the_next_line_and_month_first_dates() {
        // Dutch permit front: labels in one row, values in the row below.
        let ocr = "GESLACHT/SEX NAT./NAT. GEBOORTEDATUM/DATE OF BIRTH\nM/M UTO 27 05 1993\nVERV. VOOR/CARD EXPIRY\n23 11 2028";
        let s = suggest_fields(DocumentType::ResidencePermit, ocr, today());
        let get = |k: &str| s.iter().find(|x| x.key == k).map(|x| x.value.clone());
        assert_eq!(get("date_of_birth").as_deref(), Some("1993-05-27"));
        assert_eq!(get("expiry_date").as_deref(), Some("2028-11-23"));
        // A second number above 12 can only be the day.
        let us = suggest_fields(DocumentType::DrivingLicence, "Expiry Date 10/15/2027", today());
        assert_eq!(us[0].value, "2027-10-15");
        // Impossible dates are never suggested.
        assert!(suggest_fields(DocumentType::DrivingLicence, "Expiry Date 31-02-2027", today()).is_empty());
    }

    #[test]
    fn labelled_values_stop_at_another_label() {
        // Unreadable value: neither the next line's nor the same line's other field is taken.
        let s = suggest_fields(
            DocumentType::DrivingLicence,
            "Date of Birth unreadable\nIssue Date 16-10-2025",
            today(),
        );
        assert_eq!(
            s.iter().map(|x| x.key.as_str()).collect::<Vec<_>>(),
            ["issue_date"]
        );
        let s = suggest_fields(
            DocumentType::DrivingLicence,
            "Date of Birth ?? Expiry Date 15-10-2027",
            today(),
        );
        assert_eq!(
            s.iter().map(|x| x.key.as_str()).collect::<Vec<_>>(),
            ["expiry_date"]
        );
    }

    #[test]
    fn several_labels_in_a_row_pair_only_with_as_many_dates() {
        // OCR rows are joined left to right, so two labels over two dates pair up in order.
        let s = suggest_fields(
            DocumentType::DrivingLicence,
            "Date of Birth   Expiry Date\n01-02-1990   15-10-2027",
            today(),
        );
        let get = |k: &str| s.iter().find(|x| x.key == k).map(|x| x.value.clone());
        assert_eq!(get("date_of_birth").as_deref(), Some("1990-02-01"));
        assert_eq!(get("expiry_date").as_deref(), Some("2027-10-15"));
        // One date under two labels: which column it sits in is unknown.
        let s = suggest_fields(
            DocumentType::DrivingLicence,
            "Date of Birth   Expiry Date\n15-10-2027",
            today(),
        );
        assert!(s.is_empty(), "ambiguous columns: {s:?}");
    }

    #[test]
    fn labels_in_two_languages_for_one_field() {
        let s = suggest_fields(
            DocumentType::ResidencePermit,
            "GEBOORTEDATUM/DATE OF BIRTH 27 05 1993",
            today(),
        );
        assert_eq!(s[0].key, "date_of_birth");
        assert_eq!(s[0].value, "1993-05-27");
    }

    #[test]
    fn mrz_values_win_over_labels() {
        let ocr = "Date of Birth 01/01/1980\nIssuing Date 02/03/2020\nI<UTOD231458907<<<<<<<<<<<<<<<\n7408122F1204159UTO<<<<<<<<<<<6\nERIKSSON<<ANNA<MARIA<<<<<<<<<<";
        let s = suggest_fields(DocumentType::NationalId, ocr, today());
        let get = |k: &str| s.iter().find(|x| x.key == k).cloned().unwrap();
        assert_eq!(get("date_of_birth").value, "1974-08-12");
        assert!(get("date_of_birth").verified);
        assert_eq!(get("issue_date").value, "2020-03-02", "fills what the MRZ lacks");
    }

    #[test]
    fn labels_in_other_languages_and_without_accents() {
        let get = |ocr: &str, key: &str| {
            suggest_fields(DocumentType::InsuranceCard, ocr, today())
                .into_iter()
                .find(|x| x.key == key)
                .map(|x| x.value)
        };
        for (ocr, key, value) in [
            ("Geburtsdatum 12.08.1964", "date_of_birth", "1964-08-12"),
            ("Gültig bis 31.12.2027", "expiry_date", "2027-12-31"),
            ("GULTIG BIS 31.12.2027", "expiry_date", "2027-12-31"),
            ("Date de naissance 12/08/1964", "date_of_birth", "1964-08-12"),
            ("Date d’expiration 31/12/2027", "expiry_date", "2027-12-31"),
            ("Fecha de caducidad 31-12-2027", "expiry_date", "2027-12-31"),
            ("Válido hasta 31 12 2027", "expiry_date", "2027-12-31"),
            ("Data di nascita 12.08.1964", "date_of_birth", "1964-08-12"),
            ("Scadenza 31.12.2027", "expiry_date", "2027-12-31"),
            ("Geldig tot 31-12-2027", "expiry_date", "2027-12-31"),
            ("Data de validade 31/12/2027", "expiry_date", "2027-12-31"),
            ("Data de validade 31/12|2027", "expiry_date", "2027-12-31"),
            ("Data de nascimento 12/08/1964", "date_of_birth", "1964-08-12"),
            ("DOB 08/31/1990", "date_of_birth", "1990-08-31"),
            ("EXP 08/31/2029", "expiry_date", "2029-08-31"),
        ] {
            assert_eq!(get(ocr, key).as_deref(), Some(value), "{ocr}");
        }
        // Short labels are whole words only.
        assert_eq!(get("Expedition 31.12.2027", "expiry_date"), None);
        assert_eq!(get("Permission 31.12.2027", "issue_date"), None);
    }

    #[test]
    fn numbered_fields_of_an_eu_driving_licence() {
        let ocr = "FÜHRERSCHEIN\n1. MUSTERMANN\n2. ERIKA\n3. 12.08.1964 BERLIN\n4a. 22.01.2014 4c. LANDRATSAMT\n4b. 21.01.2029\n5. B072RRE2I55\n9. B";
        let s = suggest_fields(DocumentType::DrivingLicence, ocr, today());
        let get = |k: &str| s.iter().find(|x| x.key == k).map(|x| x.value.clone());
        assert_eq!(get("date_of_birth").as_deref(), Some("1964-08-12"));
        assert_eq!(get("issue_date").as_deref(), Some("2014-01-22"));
        assert_eq!(get("expiry_date").as_deref(), Some("2029-01-21"));
        assert_eq!(get("document_number").as_deref(), Some("B072RRE2I55"));
        assert!(s.iter().all(|x| !x.verified));

        // A bare number inside other text is not a field tag, and other documents have no such fields.
        let s = suggest_fields(
            DocumentType::DrivingLicence,
            "Main Street 5 12345 Utopia City",
            today(),
        );
        assert!(s.is_empty(), "{s:?}");
        let s = suggest_fields(DocumentType::Other, "4b. 21.01.2029\n5. B072RRE2I55", today());
        assert!(s.is_empty(), "{s:?}");
    }

    #[test]
    fn nothing_for_irrelevant_text() {
        assert!(suggest_fields(DocumentType::BankCard, "hello 12/31/2030", today()).is_empty());
        assert!(suggest_fields(DocumentType::BirthCertificate, "P<UTO", today()).is_empty());
    }

    /// Synthetic resident ID number: region 110101, the given birth date and sequence, plus
    /// the computed MOD 11-2 check character.
    fn cn_id(birth: &str, sequence: &str) -> String {
        let body = format!("110101{birth}{sequence}");
        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2];
        let sum: u32 = body
            .bytes()
            .zip(weights)
            .map(|(c, w)| u32::from(c - b'0') * w)
            .sum();
        let check = b"10X98765432"[(sum % 11) as usize] as char;
        format!("{body}{check}")
    }

    #[test]
    fn cn_resident_id_front() {
        let id = cn_id("19900307", "123");
        assert_eq!(id, "110101199003071233");
        let ocr = format!("SAMPLE NAME\n1990 3 7\n{id}\n");
        let s = suggest_fields(DocumentType::NationalId, &ocr, today());
        let get = |k: &str| s.iter().find(|x| x.key == k).cloned().unwrap();
        assert_eq!(get("document_number").value, id);
        assert!(get("document_number").verified);
        assert_eq!(get("date_of_birth").value, "1990-03-07");
        assert!(get("date_of_birth").verified);
        assert_eq!(get("sex").value, "M");
        assert!(get("sex").verified);

        // Even 17th digit; lowercase check `x` is suggested uppercase.
        let id = cn_id("19900307", "168");
        assert_eq!(id, "11010119900307168X");
        let s = suggest_fields(DocumentType::NationalId, &id.to_lowercase(), today());
        let get = |k: &str| s.iter().find(|x| x.key == k).cloned().unwrap();
        assert_eq!(get("document_number").value, "11010119900307168X");
        assert_eq!(get("sex").value, "F");
    }

    #[test]
    fn cn_resident_id_rejections() {
        let id = cn_id("19900307", "123");
        let none = |ocr: &str| {
            let s = suggest_fields(DocumentType::NationalId, ocr, today());
            assert!(s.iter().all(|x| x.key != "document_number"), "{ocr}: {s:?}");
        };
        none("110101199003071234"); // wrong check digit
        none(&format!("9{id}")); // part of a longer digit run
        none(&format!("{id}5"));
        none(&format!("{}X5", &id[..17]));
        none(&format!("{id}X")); // a longer token whose first 18 characters pass the checksum
        none(&format!("{id}A"));
        none(&format!("AB{id}"));
        none(&format!("x{id}"));
        none(&cn_id("19900230", "123")); // 30 February
        none(&cn_id("20270101", "123")); // born after today
        assert!(find_cn_resident_id(&format!("No. {id}."), today()).is_some());
        // Only for national ID cards and driving licences (whose number is the resident ID number).
        let s = suggest_fields(DocumentType::Passport, &id, today());
        assert!(s.is_empty(), "{s:?}");
        let s = suggest_fields(DocumentType::DrivingLicence, &format!("证号 {id}"), today());
        assert!(
            s.iter()
                .any(|x| x.key == "document_number" && x.value == id && x.verified),
            "{s:?}"
        );
    }

    #[test]
    fn licence_number_is_not_a_supporting_resident_id() {
        // A licence imported with the holder's ID card: the ID card's number is not the licence number.
        let id = cn_id("19900307", "123");
        let number = |ocr: &str| {
            suggest_fields(DocumentType::DrivingLicence, ocr, today())
                .into_iter()
                .find(|x| x.key == "document_number")
        };
        let got = number(&format!("公民身份号码 {id}\nLicence Number DL1234567")).unwrap();
        assert_eq!((got.value.as_str(), got.verified), ("DL1234567", false));
        let got = number(&format!("{id}\n5. DL1234567")).unwrap();
        assert_eq!((got.value.as_str(), got.verified), ("DL1234567", false));
        assert_eq!(number(&format!("居民身份证号码 {id}")), None);
        // The same number printed as the licence's 证号 is its number.
        let got = number(&format!("公民身份号码 {id}\n证号 {id}")).unwrap();
        assert_eq!((got.value, got.verified), (id, true));
    }

    #[test]
    fn cn_names() {
        let id = cn_id("19900307", "123");
        let names = |ocr: &str| {
            let s = suggest_fields(DocumentType::NationalId, ocr, today());
            let get = |k: &str| {
                s.iter()
                    .find(|x| x.key == k)
                    .map(|x| (x.value.clone(), x.verified))
            };
            (get("surname"), get("given_names"))
        };
        let some = |v: &str| Some((v.to_string(), false));

        assert_eq!(
            names(&format!("姓名 张三\n性别 男 民族 汉\n公民身份号码 {id}")),
            (some("张"), some("三"))
        );
        assert_eq!(names("姓 名 王 小 明"), (some("王"), some("小明")));
        assert_eq!(names("姓名：欧阳娜娜"), (some("欧阳"), some("娜娜")));
        assert_eq!(
            names("姓名 欧阳"),
            (some("欧"), some("阳")),
            "a two-character name has a one-character surname"
        );
        assert_eq!(names("姓名 Name 李四"), (some("李"), some("四")));
        assert_eq!(names("姓名\n赵六\n性别 女"), (some("赵"), some("六")));
        assert_eq!(names("姓名 买买提•艾力"), (None, some("买买提·艾力")));
        assert_eq!(
            names("姓名 张三性别男"),
            (some("张"), some("三")),
            "stops at the next label"
        );

        assert_eq!(names("姓名\n性别 男"), (None, None), "a label is not a name");
        assert_eq!(names("姓名 张"), (None, None), "too short");
        assert_eq!(names("姓名\nZHANG SAN"), (None, None));
        assert_eq!(names("张三"), (None, None), "no label");

        // MRZ names win.
        let s = suggest_fields(DocumentType::Passport, "P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<<<<\nL898902C36UTO7408122F1204159ZE184226B<<<<<10\n姓名 张三", today());
        assert_eq!(s.iter().find(|x| x.key == "surname").unwrap().value, "ERIKSSON");
    }

    #[test]
    fn cn_validity_period() {
        let s = suggest_fields(DocumentType::NationalId, "2016.03.07-2036.03.07", today());
        let get = |k: &str| s.iter().find(|x| x.key == k).cloned().unwrap();
        assert_eq!(get("issue_date").value, "2016-03-07");
        assert_eq!(get("expiry_date").value, "2036-03-07");
        assert!(s.iter().all(|x| !x.verified));

        for ocr in [
            "2016.03.07 – 2036.03.07",
            "x 2016.03.07—2036.03.07 y",
            "2016.03.07 -2036.03.07",
        ] {
            assert_eq!(
                find_validity_period(ocr),
                Some((Date::new(2016, 3, 7).unwrap(), Date::new(2036, 3, 7))),
                "{ocr}"
            );
        }
        // Long-term card: the end is text.
        let s = suggest_fields(DocumentType::NationalId, "2016.03.07-Long-term", today());
        assert_eq!(s.len(), 1);
        assert_eq!(
            (s[0].key.as_str(), s[0].value.as_str()),
            ("issue_date", "2016-03-07")
        );
        // No separator, impossible dates, or a longer digit run: nothing.
        assert_eq!(find_validity_period("2016.03.07 2036.03.07"), None);
        assert_eq!(find_validity_period("2016.02.30-2036.02.28"), None);
        assert_eq!(find_validity_period("12016.03.07-2036.03.07"), None);
        assert_eq!(
            find_validity_period("2016.03.07-2036.02.30"),
            Some((Date::new(2016, 3, 7).unwrap(), None))
        );
    }

    #[test]
    fn mrz_values_win_over_cn_resident_id() {
        let id = cn_id("19900307", "123");
        let ocr = format!("{id}\nI<UTOD231458907<<<<<<<<<<<<<<<\n7408122F1204159UTO<<<<<<<<<<<6\nERIKSSON<<ANNA<MARIA<<<<<<<<<<");
        let s = suggest_fields(DocumentType::NationalId, &ocr, today());
        let get = |k: &str| s.iter().find(|x| x.key == k).cloned().unwrap();
        assert_eq!(get("document_number").value, "D23145890");
        assert_eq!(get("date_of_birth").value, "1974-08-12");
        assert_eq!(get("sex").value, "F");
    }

    #[test]
    fn certificate_numbers_and_dates() {
        let today = Date::new(2026, 6, 1).unwrap();
        // Numbers and dates only: `degree_names_subjects_and_schools` covers the rest.
        let got = |t: DocumentType, text: &str| -> Vec<(String, String)> {
            let mut v: Vec<(String, String)> = suggest_fields(t, text, today)
                .into_iter()
                .filter(|s| !["qualification", "field_of_study", "institution"].contains(&s.key.as_str()))
                .map(|s| (s.key, s.value))
                .collect();
            v.sort();
            v
        };
        let pairs = |v: &[(&str, &str)]| -> Vec<(String, String)> {
            let mut v: Vec<(String, String)> =
                v.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect();
            v.sort();
            v
        };
        let degree = "UNIVERSITY OF EXAMPLE\nBachelor of Engineering\nDate of award: 30 June 2019\n\
                      Certificate No. UOE-2019-04512";
        assert_eq!(
            got(DocumentType::Degree, degree),
            pairs(&[
                ("certificate_number", "UOE-2019-04512"),
                ("issue_date", "2019-06-30")
            ])
        );
        let cn_degree = "学士学位证书\n证书编号：1000342019001234";
        assert_eq!(
            got(DocumentType::Degree, cn_degree),
            pairs(&[("certificate_number", "1000342019001234")])
        );
        let clearance = "POLICE CLEARANCE CERTIFICATE\nReference Number\nPCC/2026/778812\n\
                         Date of issue 12.03.2026\nValid until 12.09.2026";
        assert_eq!(
            got(DocumentType::PoliceClearance, clearance),
            pairs(&[
                ("certificate_number", "PCC/2026/778812"),
                ("expiry_date", "2026-09-12"),
                ("issue_date", "2026-03-12"),
            ])
        );
        let licence = "MEDICAL COUNCIL\nLicence to practise\nRegistration No 7712345\nExpiry date 31/12/2027";
        assert_eq!(
            got(DocumentType::ProfessionalLicence, licence),
            pairs(&[("document_number", "7712345"), ("expiry_date", "2027-12-31")])
        );
        // A number after another field's label on the row isn't the certificate's.
        let joined = "Certificate No.   Passport No. E12345678";
        assert_eq!(got(DocumentType::PoliceClearance, joined), pairs(&[]));
        // A reissued degree certificate: the award date, not the reissue date, is the date awarded.
        let reissued = "MASTER OF SCIENCE\nDate of issue 01.09.2024\nDate of award 15.07.2012";
        assert_eq!(
            got(DocumentType::Degree, reissued),
            pairs(&[("issue_date", "2012-07-15")])
        );
        // Without an award date a degree gets no date: a reissue date isn't the date awarded.
        let reissue_only = "MASTER OF SCIENCE\nDate of issue 01.09.2024";
        assert_eq!(got(DocumentType::Degree, reissue_only), pairs(&[]));
        // An empty label's next row belongs to the field it names.
        let empty_award = "BACHELOR OF ARTS\nDate of award\nCertificate No. 2019-06-30";
        assert_eq!(got(DocumentType::Degree, empty_award), pairs(&[]));
        // A clearance doesn't take the holder's resident ID as its number.
        let cn_clearance = "无犯罪记录证明\n身份证号码 11010519491231002X";
        assert_eq!(got(DocumentType::PoliceClearance, cn_clearance), pairs(&[]));
        // Nor from below an empty number label, captioned or not, nor beside the label.
        for text in [
            "无犯罪记录证明\n证书编号\n身份证号码 11010519491231002X",
            "无犯罪记录证明\n证书编号\n公民身份号码 11010519491231002X",
            "无犯罪记录证明\n证书编号\n11010519491231002X",
            "无犯罪记录证明\n证书编号 11010519491231002X",
        ] {
            assert_eq!(got(DocumentType::PoliceClearance, text), pairs(&[]), "{text}");
        }
        // Nor a licence its holder's Emirates ID, captioned or not.
        for text in [
            "Licence to practise\nRegistration No\nEmirates ID 784-1990-1234567-6",
            "Licence to practise\nRegistration No\n784-1990-1234567-6",
            "Licence to practise\nRegistration No.  ID Number 784-1990-1234567-6",
            // OCR may drop the hyphens.
            "Licence to practise\nRegistration No\n784199012345676",
            "MEDICAL LICENCE\nLicence No.\n784199012345676",
        ] {
            assert_eq!(got(DocumentType::ProfessionalLicence, text), pairs(&[]), "{text}");
        }
        // The same for a licence's own "Licence No." label.
        for text in [
            "MEDICAL LICENCE\nLicence No.\nEmirates ID 784-1990-1234567-6",
            "MEDICAL LICENCE\nLicense Number\n784-1990-1234567-6",
        ] {
            assert_eq!(got(DocumentType::ProfessionalLicence, text), pairs(&[]), "{text}");
        }
        assert_eq!(
            got(
                DocumentType::ProfessionalLicence,
                "MEDICAL LICENSE\nLicense No MD-123456"
            ),
            pairs(&[("document_number", "MD-123456")])
        );
        // A licence's own number wins over a generic reference printed above it.
        let referenced = "MEDICAL LICENCE\nApplication Reference No. APP-12345\nLicence No. MD-67890";
        assert_eq!(
            got(DocumentType::ProfessionalLicence, referenced),
            pairs(&[("document_number", "MD-67890")])
        );
        let clearance_ref =
            "POLICE CLEARANCE CERTIFICATE\nReference No. REF-55501\nCertificate No. PCC-778812";
        assert_eq!(
            got(DocumentType::PoliceClearance, clearance_ref),
            pairs(&[("certificate_number", "PCC-778812")])
        );
        // A number label beside an ID caption still reads its own value.
        let beside = "证书编号 ZS2026001234 身份证号码 11010519491231002X";
        assert_eq!(
            got(DocumentType::PoliceClearance, beside),
            pairs(&[("certificate_number", "ZS2026001234")])
        );
        // Labels side by side with their values on the row below: which date is whose can't be told.
        let side_by_side = "MASTER OF SCIENCE\nDate of issue    Date awarded\n01.09.2024    15.07.2012";
        assert_eq!(got(DocumentType::Degree, side_by_side), pairs(&[]));
        let numbers = "POLICE CLEARANCE\nPassport No.    Reference No.\nE12345678    PCC/2026/778812";
        assert_eq!(got(DocumentType::PoliceClearance, numbers), pairs(&[]));
    }

    #[test]
    fn degree_names_subjects_and_schools() {
        let got = |text: &str| -> Vec<(String, String)> {
            let mut v: Vec<(String, String)> = suggest_fields(DocumentType::Degree, text, today())
                .into_iter()
                .filter(|s| ["qualification", "field_of_study", "institution"].contains(&s.key.as_str()))
                .map(|s| (s.key, s.value))
                .collect();
            v.sort();
            v
        };
        let pairs = |v: &[(&str, &str)]| -> Vec<(String, String)> {
            let mut v: Vec<(String, String)> =
                v.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect();
            v.sort();
            v
        };
        let cases: &[(&str, &[(&str, &str)])] = &[
            (
                "UNIVERSITY OF EXAMPLE\nBachelor of Engineering\nDate of award: 30 June 2019",
                &[
                    ("institution", "UNIVERSITY OF EXAMPLE"),
                    ("qualification", "Bachelor of Engineering"),
                ],
            ),
            (
                "The University of Example\nhas conferred upon\nJANE SMITH\nthe degree of\n\
                 Bachelor of Science in Computer Science\nwith First Class Honours",
                &[
                    ("field_of_study", "Computer Science"),
                    ("institution", "The University of Example"),
                    ("qualification", "Bachelor of Science"),
                ],
            ),
            (
                "Master’s Degree in Finance",
                &[("field_of_study", "Finance"), ("qualification", "Master’s Degree")],
            ),
            (
                "MASTER IN MANAGEMENT\nESCP Business School",
                &[("field_of_study", "MANAGEMENT"), ("qualification", "MASTER")],
            ),
            // A wrapped title.
            (
                "MASTER\nOF BUSINESS ADMINISTRATION",
                &[("qualification", "MASTER OF BUSINESS ADMINISTRATION")],
            ),
            // A name inside a sentence ends where the sentence goes on.
            (
                "awarded the degree of Doctor of Philosophy on 12 May 2021",
                &[("qualification", "Doctor of Philosophy")],
            ),
            (
                "Bachelor of Arts\nMajor: History",
                &[("field_of_study", "History"), ("qualification", "Bachelor of Arts")],
            ),
            (
                "学士学位证书\n张三，男，1990年1月1日生。在北京大学计算机科学与技术专业完成了本科学习计划，\n\
                 业已毕业。经审核符合《中华人民共和国学位条例》的规定，授予工学学士学位。",
                &[
                    ("field_of_study", "计算机科学与技术"),
                    ("institution", "北京大学"),
                    ("qualification", "工学学士学位"),
                ],
            ),
            ("硕士学位证书\n授予 工商管理 硕士 学位", &[("qualification", "工商管理硕士学位")]),
            ("学士学位证书", &[("qualification", "学士学位")]),
            (
                "学士学位证书\n清华大学",
                &[("institution", "清华大学"), ("qualification", "学士学位")],
            ),
            // A bilingual certificate: the subject in Chinese.
            (
                "Bachelor of Engineering\n专业：计算机科学",
                &[("field_of_study", "计算机科学"), ("qualification", "Bachelor of Engineering")],
            ),
            // "and" belongs to names and subjects.
            (
                "Bachelor of Arts in History and Politics",
                &[("field_of_study", "History and Politics"), ("qualification", "Bachelor of Arts")],
            ),
            ("Bachelor of Business and Commerce", &[("qualification", "Bachelor of Business and Commerce")]),
            // A one-word title isn't joined to the holder's name below it.
            ("PhD\nJANE SMITH", &[("qualification", "PhD")]),
            ("DOCTOR\nOF PHILOSOPHY", &[("qualification", "DOCTOR OF PHILOSOPHY")]),
            (
                "Master of Arts in Teaching English for Speakers of Other Languages",
                &[
                    ("field_of_study", "Teaching English for Speakers of Other Languages"),
                    ("qualification", "Master of Arts"),
                ],
            ),
            ("北京大学医学院\n学士学位证书", &[("institution", "北京大学医学院"), ("qualification", "学士学位")]),
            (
                "Bachelor of Arts   Major: History",
                &[("field_of_study", "History"), ("qualification", "Bachelor of Arts")],
            ),
            (
                "清华大学\n专业：物理学\n理学博士",
                &[
                    ("field_of_study", "物理学"),
                    ("institution", "清华大学"),
                    ("qualification", "理学博士学位"),
                ],
            ),
            (
                "جامعة الإمارات العربية المتحدة\nدرجة البكالوريوس في الهندسة",
                &[
                    ("field_of_study", "الهندسة"),
                    ("institution", "جامعة الإمارات العربية المتحدة"),
                    ("qualification", "بكالوريوس"),
                ],
            ),
        ];
        for (text, expected) in cases {
            assert_eq!(got(text), pairs(expected), "{text}");
        }
    }
}
