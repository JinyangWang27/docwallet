//! Field suggestions from OCR text. Suggestions are never authoritative:
//! `verified` is true only when a checksum confirms the value.

use crate::date::Date;
use crate::mrz::{parse_mrz, MrzResult};
use crate::template::{template, DocumentType, FieldKind};
use crate::validate::{iban_length, iban_valid, luhn_valid, normalize};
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
    out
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

fn find_card_number(text: &str) -> Option<String> {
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
    fn nothing_for_irrelevant_text() {
        assert!(suggest_fields(DocumentType::BankCard, "hello 12/31/2030", today()).is_empty());
        assert!(suggest_fields(DocumentType::BirthCertificate, "P<UTO", today()).is_empty());
    }
}
