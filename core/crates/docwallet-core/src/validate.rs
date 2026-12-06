//! Field normalization, validation and display formatting.

use crate::date::Date;
use crate::template::FieldKind;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ValidationIssue {
    InvalidDate,
    InvalidMonthYear,
    InvalidCountryCode,
    InvalidCharacters,
    InvalidLength,
    InvalidChecksum,
    InvalidSex,
}

fn collapse_whitespace(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn strip_whitespace(s: &str) -> String {
    s.chars().filter(|c| !c.is_whitespace()).collect()
}

/// Canonical stored form of a value. Never fails: values that cannot be
/// understood are returned trimmed so the user's input is not lost.
pub fn normalize(kind: FieldKind, raw: &str) -> String {
    let raw = raw.trim();
    match kind {
        FieldKind::Text | FieldKind::Name | FieldKind::Phone => collapse_whitespace(raw),
        FieldKind::Address => raw
            .lines()
            .map(collapse_whitespace)
            .filter(|l| !l.is_empty())
            .collect::<Vec<_>>()
            .join("\n"),
        FieldKind::Country | FieldKind::DocumentNumber | FieldKind::Iban | FieldKind::Bic => {
            strip_whitespace(raw).to_uppercase()
        }
        FieldKind::CardNumber => raw.chars().filter(|c| !c.is_whitespace() && *c != '-').collect(),
        FieldKind::Date => normalize_date(raw).unwrap_or_else(|| raw.to_string()),
        FieldKind::MonthYear => normalize_month_year(raw).unwrap_or_else(|| raw.to_string()),
        FieldKind::Sex => match raw.to_uppercase().as_str() {
            "M" | "MALE" => "M".into(),
            "F" | "FEMALE" => "F".into(),
            "X" | "<" => "X".into(),
            other => other.to_string(),
        },
        FieldKind::Mrz => raw
            .lines()
            .map(|l| strip_whitespace(l).to_uppercase().replace(['«', '‹'], "<"))
            .filter(|l| !l.is_empty())
            .collect::<Vec<_>>()
            .join("\n"),
    }
}

/// Accepts `YYYY-MM-DD`, `YYYY/MM/DD`, `YYYY.MM.DD` and `DD.MM.YYYY`.
fn normalize_date(raw: &str) -> Option<String> {
    let parts: Vec<&str> = raw.split(['-', '/', '.']).collect();
    let [a, b, c] = parts[..] else { return None };
    let (y, m, d) = match (a.len(), c.len()) {
        (4, 1..=2) => (a, b, c),
        (1..=2, 4) if raw.contains('.') => (c, b, a),
        _ => return None,
    };
    Date::new(y.parse().ok()?, m.parse().ok()?, d.parse().ok()?).map(|d| d.to_string())
}

/// Accepts `MM/YY`, `MM/YYYY`, `MM-YY`, `MMYY`; returns `MM/YY`.
fn normalize_month_year(raw: &str) -> Option<String> {
    let digits: String = raw.chars().filter(|c| !c.is_whitespace()).collect();
    // Byte slicing below is only safe on ASCII.
    if !digits.is_ascii() {
        return None;
    }
    let (m, y) = match digits.split_once(['/', '-']) {
        Some((m, y)) => (m, y),
        None if digits.len() == 4 => digits.split_at(2),
        None => return None,
    };
    let month: u8 = m.parse().ok()?;
    let year: u32 = y.parse().ok()?;
    let year = match y.len() {
        2 => year,
        4 if year >= 2000 => year - 2000,
        _ => return None,
    };
    ((1..=12).contains(&month) && year < 100).then(|| format!("{month:02}/{year:02}"))
}

/// Validates an already-normalized value. Empty values are valid (fields are optional).
pub fn validate(kind: FieldKind, value: &str) -> Option<ValidationIssue> {
    if value.is_empty() {
        return None;
    }
    let all = |pred: fn(char) -> bool| value.chars().all(pred);
    match kind {
        FieldKind::Text | FieldKind::Name | FieldKind::Address => None,
        FieldKind::Phone => (!all(|c| c.is_ascii_digit() || " +-()./".contains(c)))
            .then_some(ValidationIssue::InvalidCharacters),
        FieldKind::Date => Date::parse_iso(value)
            .is_none()
            .then_some(ValidationIssue::InvalidDate),
        FieldKind::MonthYear => (normalize_month_year(value).as_deref() != Some(value))
            .then_some(ValidationIssue::InvalidMonthYear),
        // ICAO uses alpha-3 codes plus a few specials (e.g. "D" for Germany); ISO alpha-2 also accepted.
        FieldKind::Country => (!(1..=3).contains(&value.len()) || !all(|c| c.is_ascii_uppercase()))
            .then_some(ValidationIssue::InvalidCountryCode),
        FieldKind::DocumentNumber => {
            if !all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '/') {
                Some(ValidationIssue::InvalidCharacters)
            } else {
                (value.len() > 30).then_some(ValidationIssue::InvalidLength)
            }
        }
        FieldKind::CardNumber => {
            if !all(|c| c.is_ascii_digit()) {
                Some(ValidationIssue::InvalidCharacters)
            } else if !(12..=19).contains(&value.len()) {
                Some(ValidationIssue::InvalidLength)
            } else {
                (!luhn_valid(value)).then_some(ValidationIssue::InvalidChecksum)
            }
        }
        FieldKind::Iban => {
            if !all(|c| c.is_ascii_alphanumeric()) {
                Some(ValidationIssue::InvalidCharacters)
            } else if !(15..=34).contains(&value.len()) {
                Some(ValidationIssue::InvalidLength)
            } else {
                (!iban_valid(value)).then_some(ValidationIssue::InvalidChecksum)
            }
        }
        FieldKind::Bic => {
            let ok = (value.len() == 8 || value.len() == 11)
                && all(|c| c.is_ascii_alphanumeric())
                && value[..6].chars().all(|c| c.is_ascii_alphabetic());
            (!ok).then_some(ValidationIssue::InvalidCharacters)
        }
        FieldKind::Sex => (!["M", "F", "X"].contains(&value)).then_some(ValidationIssue::InvalidSex),
        FieldKind::Mrz => (!all(|c| c.is_ascii_uppercase() || c.is_ascii_digit() || c == '<' || c == '\n'))
            .then_some(ValidationIssue::InvalidCharacters),
    }
}

pub fn luhn_valid(digits: &str) -> bool {
    let mut sum = 0;
    for (i, c) in digits.chars().rev().enumerate() {
        let Some(mut d) = c.to_digit(10) else { return false };
        if i % 2 == 1 {
            d *= 2;
            if d > 9 {
                d -= 9;
            }
        }
        sum += d;
    }
    !digits.is_empty() && sum % 10 == 0
}

/// ISO 13616 mod-97 check. Expects normalized (uppercase, no spaces) input.
/// IBAN length per country (SWIFT IBAN registry); `None` for countries not listed.
pub fn iban_length(country: &str) -> Option<usize> {
    const LENGTHS: &[(&str, usize)] = &[
        ("AD", 24),
        ("AE", 23),
        ("AL", 28),
        ("AT", 20),
        ("AZ", 28),
        ("BA", 20),
        ("BE", 16),
        ("BG", 22),
        ("BH", 22),
        ("BR", 29),
        ("BY", 28),
        ("CH", 21),
        ("CR", 22),
        ("CY", 28),
        ("CZ", 24),
        ("DE", 22),
        ("DK", 18),
        ("DO", 28),
        ("EE", 20),
        ("EG", 29),
        ("ES", 24),
        ("FI", 18),
        ("FO", 18),
        ("FR", 27),
        ("GB", 22),
        ("GE", 22),
        ("GI", 23),
        ("GL", 18),
        ("GR", 27),
        ("GT", 28),
        ("HR", 21),
        ("HU", 28),
        ("IE", 22),
        ("IL", 23),
        ("IQ", 23),
        ("IS", 26),
        ("IT", 27),
        ("JO", 30),
        ("KW", 30),
        ("KZ", 20),
        ("LB", 28),
        ("LC", 32),
        ("LI", 21),
        ("LT", 20),
        ("LU", 20),
        ("LV", 21),
        ("MC", 27),
        ("MD", 24),
        ("ME", 22),
        ("MK", 19),
        ("MR", 27),
        ("MT", 31),
        ("MU", 30),
        ("NL", 18),
        ("NO", 15),
        ("PK", 24),
        ("PL", 28),
        ("PS", 29),
        ("PT", 25),
        ("QA", 29),
        ("RO", 24),
        ("RS", 22),
        ("SA", 24),
        ("SC", 31),
        ("SE", 24),
        ("SI", 19),
        ("SK", 24),
        ("SM", 27),
        ("ST", 25),
        ("SV", 28),
        ("TL", 23),
        ("TN", 24),
        ("TR", 26),
        ("UA", 29),
        ("VA", 22),
        ("VG", 24),
        ("XK", 20),
    ];
    LENGTHS.iter().find(|(c, _)| *c == country).map(|&(_, n)| n)
}

pub fn iban_valid(iban: &str) -> bool {
    if iban.len() < 15
        || !iban.is_ascii()
        || !iban[..2].chars().all(|c| c.is_ascii_uppercase())
        || iban_length(&iban[..2]).is_some_and(|n| n != iban.len())
        || !iban[2..4].chars().all(|c| c.is_ascii_digit())
        // Check digits 00, 01 and 99 can satisfy mod-97 but are never issued.
        || !(2..=98).contains(&iban[2..4].parse::<u8>().unwrap_or(0))
    {
        return false;
    }
    let mut rem: u32 = 0;
    for c in iban[4..].chars().chain(iban[..4].chars()) {
        let Some(v) = c.to_digit(36) else { return false };
        rem = if v < 10 {
            (rem * 10 + v) % 97
        } else {
            (rem * 100 + v) % 97
        };
    }
    rem == 1
}

/// Human-friendly grouping for revealed values (copy always uses the normalized value).
pub fn format_for_display(kind: FieldKind, value: &str) -> String {
    match kind {
        FieldKind::CardNumber | FieldKind::Iban => value
            .chars()
            .collect::<Vec<_>>()
            .chunks(4)
            .map(|c| c.iter().collect::<String>())
            .collect::<Vec<_>>()
            .join(" "),
        _ => value.to_string(),
    }
}

/// Expiry date implied by a field value: a full date, or the last day of an `MM/YY` month.
pub fn expiry_date_from_value(kind: FieldKind, value: &str) -> Option<Date> {
    match kind {
        FieldKind::Date => Date::parse_iso(value),
        FieldKind::MonthYear => {
            let (m, y) = normalize_month_year(value)?
                .split_once('/')
                .map(|(m, y)| (m.to_string(), y.to_string()))?;
            let first_of_next = match m.parse::<u8>().ok()? {
                12 => Date::new(2001 + y.parse::<i32>().ok()?, 1, 1)?,
                m => Date::new(2000 + y.parse::<i32>().ok()?, m + 1, 1)?,
            };
            Some(first_of_next.add_days(-1))
        }
        _ => None,
    }
}

/// Card security codes must never be stored. Checks custom field labels.
///
/// Unambiguous terms are rejected anywhere in the label; generic ones ("security code", "CSC")
/// only as the whole label, so e.g. "Social security code" stays allowed.
pub fn is_forbidden_field_label(label: &str) -> bool {
    let compact: String = label
        .to_lowercase()
        .chars()
        .filter(|c| c.is_alphanumeric())
        .collect();
    [
        "cvv",
        "cvc",
        "安全码",
        "校验码",
        "cardsecuritycode",
        "cardverification",
    ]
    .iter()
    .any(|t| compact.contains(t))
        || ["securitycode", "csc", "cid", "cav2"].contains(&compact.as_str())
}

/// ISO 7064 MOD 11-2 check of an 18-character Chinese resident ID number: 17 digits and a
/// check character (digit or `X`, either case). Checks the format and checksum only.
pub fn cn_resident_id_valid(id: &str) -> bool {
    const WEIGHTS: [u32; 17] = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2];
    const CHECK: &[u8; 11] = b"10X98765432";
    let b = id.as_bytes();
    if b.len() != 18 || !b[..17].iter().all(u8::is_ascii_digit) {
        return false;
    }
    let sum: u32 = b[..17]
        .iter()
        .zip(WEIGHTS)
        .map(|(c, w)| u32::from(c - b'0') * w)
        .sum();
    b[17].to_ascii_uppercase() == CHECK[(sum % 11) as usize]
}

#[cfg(test)]
mod tests {
    use super::*;
    use FieldKind as K;

    #[test]
    fn normalizes() {
        assert_eq!(normalize(K::Name, "  Erika   Mustermann "), "Erika Mustermann");
        assert_eq!(
            normalize(K::CardNumber, "4111 1111-1111 1111"),
            "4111111111111111"
        );
        assert_eq!(
            normalize(K::Iban, "de89 3704 0044 0532 0130 00"),
            "DE89370400440532013000"
        );
        assert_eq!(normalize(K::Date, "01.02.2030"), "2030-02-01");
        assert_eq!(normalize(K::Date, "2030/2/1"), "2030-02-01");
        assert_eq!(
            normalize(K::Date, "02/01/2030"),
            "02/01/2030",
            "ambiguous slash dates are kept"
        );
        assert_eq!(normalize(K::MonthYear, "7/2031"), "07/31");
        assert_eq!(normalize(K::MonthYear, "0731"), "07/31");
        assert_eq!(
            normalize(K::MonthYear, "1€"),
            "1€",
            "non-ASCII input must not panic"
        );
        assert_eq!(
            validate(K::MonthYear, "1€"),
            Some(ValidationIssue::InvalidMonthYear)
        );
        assert_eq!(expiry_date_from_value(K::MonthYear, "1€"), None);
        assert_eq!(normalize(K::Sex, "female"), "F");
        assert_eq!(normalize(K::Country, " d "), "D");
        assert_eq!(
            normalize(K::Address, " 1  Main St \n\n  Springfield "),
            "1 Main St\nSpringfield"
        );
        assert_eq!(normalize(K::Mrz, "p<utoeriksson«« anna\n"), "P<UTOERIKSSON<<ANNA");
    }

    #[test]
    fn validates() {
        assert_eq!(validate(K::CardNumber, "4111111111111111"), None);
        assert_eq!(
            validate(K::CardNumber, "4111111111111112"),
            Some(ValidationIssue::InvalidChecksum)
        );
        assert_eq!(
            validate(K::CardNumber, "41111"),
            Some(ValidationIssue::InvalidLength)
        );
        assert_eq!(validate(K::Iban, "DE89370400440532013000"), None);
        assert_eq!(validate(K::Iban, "GB82WEST12345698765432"), None);
        assert_eq!(
            validate(K::Iban, "DE89370400440532013001"),
            Some(ValidationIssue::InvalidChecksum)
        );
        assert_eq!(validate(K::Iban, "AT611904300234573201"), None);
        assert!(!iban_valid("DE8937040044053201300"), "wrong length for DE");
        assert!(
            !iban_valid("DE00000000000000000066"),
            "check digits 00 are never valid"
        );
        assert_eq!(
            validate(K::Date, "2030-02-30"),
            Some(ValidationIssue::InvalidDate)
        );
        assert_eq!(validate(K::Country, "UTO"), None);
        assert_eq!(
            validate(K::Country, "Utopia"),
            Some(ValidationIssue::InvalidCountryCode)
        );
        assert_eq!(validate(K::Bic, "DEUTDEFF500"), None);
        assert_eq!(
            validate(K::Bic, "DEU1DEFF"),
            Some(ValidationIssue::InvalidCharacters)
        );
        assert_eq!(
            validate(K::MonthYear, "13/30"),
            Some(ValidationIssue::InvalidMonthYear)
        );
        assert_eq!(validate(K::Sex, "Q"), Some(ValidationIssue::InvalidSex));
        assert_eq!(validate(K::DocumentNumber, "L898902C3"), None);
        assert_eq!(
            validate(K::DocumentNumber, "L89 8902"),
            Some(ValidationIssue::InvalidCharacters)
        );
        assert_eq!(validate(K::Text, ""), None);
    }

    #[test]
    fn luhn() {
        assert!(luhn_valid("79927398713"));
        assert!(!luhn_valid("79927398710"));
        assert!(!luhn_valid(""));
    }

    #[test]
    fn display_and_expiry() {
        assert_eq!(
            format_for_display(K::CardNumber, "4111111111111111"),
            "4111 1111 1111 1111"
        );
        assert_eq!(
            expiry_date_from_value(K::MonthYear, "02/28"),
            Date::new(2028, 2, 29)
        );
        assert_eq!(
            expiry_date_from_value(K::MonthYear, "12/30"),
            Date::new(2030, 12, 31)
        );
        assert_eq!(
            expiry_date_from_value(K::Date, "2030-01-05"),
            Date::new(2030, 1, 5)
        );
        assert_eq!(expiry_date_from_value(K::Text, "2030-01-05"), None);
    }

    #[test]
    fn forbids_card_security_codes() {
        for l in ["CVV", "cvc2", "Security code", "CSC", "安全码", "Card CVV"] {
            assert!(is_forbidden_field_label(l), "{l}");
        }
        for l in ["Notes", "PIN hint", "Incident number"] {
            assert!(!is_forbidden_field_label(l), "{l}");
        }
    }

    #[test]
    fn security_code_is_forbidden_only_as_a_card_code() {
        for l in [
            "Security code",
            "security-code",
            "Card security code",
            "Card verification value",
            "CID",
            "CAV2",
            "校验码",
        ] {
            assert!(is_forbidden_field_label(l), "{l}");
        }
        for l in [
            "Social Security code",
            "Alarm security code",
            "Security code hint",
            "CSC office",
            "Incident ID",
        ] {
            assert!(!is_forbidden_field_label(l), "{l}");
        }
    }

    #[test]
    fn cn_resident_id_checksum() {
        // Synthetic: region 110101, born 1990-03-07, sequence 123.
        assert!(cn_resident_id_valid("110101199003071233"));
        assert!(!cn_resident_id_valid("110101199003071234"));
        // Synthetic number whose check character is X, in either case.
        assert!(cn_resident_id_valid("11010119900307125X"));
        assert!(cn_resident_id_valid("11010119900307125x"));
        assert!(!cn_resident_id_valid("110101199003071250"));
        assert!(!cn_resident_id_valid("11010119900307123"), "too short");
        assert!(!cn_resident_id_valid("1101011990030712333"), "too long");
        assert!(!cn_resident_id_valid("11010119900307A233"), "non-digit body");
    }
}
