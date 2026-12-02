//! ICAO 9303 machine-readable zone parsing (TD1 ID cards, TD2, TD3 passports).

use crate::date::Date;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MrzFormat {
    Td1,
    Td2,
    Td3,
}

impl MrzFormat {
    fn shape(self) -> (usize, usize) {
        match self {
            MrzFormat::Td1 => (3, 30),
            MrzFormat::Td2 => (2, 36),
            MrzFormat::Td3 => (2, 44),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MrzChecks {
    pub document_number: bool,
    /// TD3 personal-number check digit; `true` for formats without one.
    pub personal_number: bool,
    pub birth_date: bool,
    pub expiry_date: bool,
    pub composite: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MrzResult {
    pub format: MrzFormat,
    pub document_code: String,
    pub issuing_country: String,
    pub surname: String,
    pub given_names: String,
    pub document_number: String,
    pub nationality: String,
    pub birth_date: Option<Date>,
    pub sex: String,
    pub expiry_date: Option<Date>,
    pub optional_data: String,
    pub checks: MrzChecks,
    /// True only when every check digit matches.
    pub valid: bool,
    /// The normalized MRZ lines joined with `\n`.
    pub raw: String,
}

pub fn char_value(c: char) -> Option<u32> {
    match c {
        '<' => Some(0),
        '0'..='9' => c.to_digit(10),
        'A'..='Z' => Some(c as u32 - 'A' as u32 + 10),
        _ => None,
    }
}

pub fn check_digit(s: &str) -> Option<u32> {
    const W: [u32; 3] = [7, 3, 1];
    s.chars()
        .enumerate()
        .try_fold(0, |acc, (i, c)| Some(acc + char_value(c)? * W[i % 3]))
        .map(|sum| sum % 10)
}

/// Mandatory check digits must be real digits: a '<' here means OCR lost the digit.
fn check(field: &str, digit: char) -> bool {
    digit.is_ascii_digit() && check_digit(field) == digit.to_digit(10)
}

/// The TD3 personal-number check digit may be '<' when the personal number is empty.
fn check_optional(field: &str, digit: char) -> bool {
    (digit == '<' && field.chars().all(|c| c == '<')) || check(field, digit)
}

/// OCR often confuses letters and digits; only applied where the spec requires digits.
fn repair_digits(s: &str) -> String {
    s.chars()
        .map(|c| match c {
            'O' | 'Q' | 'D' => '0',
            'I' | 'L' => '1',
            'Z' => '2',
            'S' => '5',
            'G' => '6',
            'B' => '8',
            other => other,
        })
        .collect()
}

/// The reverse confusion, only applied where the spec allows letters and fillers but never digits
/// (document code, country codes, names): "UT0" is "UTO".
fn repair_letters(s: &str) -> String {
    s.chars()
        .map(|c| match c {
            '0' => 'O',
            '1' => 'I',
            '2' => 'Z',
            '5' => 'S',
            '6' => 'G',
            '8' => 'B',
            other => other,
        })
        .collect()
}

fn text(s: &str) -> String {
    s.trim_end_matches('<').replace('<', " ").trim().to_string()
}

fn yymmdd(s: &str, birth: bool, today: Date) -> Option<Date> {
    let yy: i32 = s.get(0..2)?.parse().ok()?;
    let (month, day) = (s.get(2..4)?.parse().ok()?, s.get(4..6)?.parse().ok()?);
    let current_century = today.year - today.year.rem_euclid(100);
    let date = Date::new(current_century + yy, month, day)?;
    let previous = || Date::new(current_century - 100 + yy, month, day);
    if birth {
        // A birth date can't be in the future: compare whole dates, not just the two-digit year.
        if date > today {
            previous()
        } else {
            Some(date)
        }
    } else if date.year > today.year + 50 {
        previous()
    } else {
        Some(date)
    }
}

fn names(s: &str) -> (String, String) {
    let s = s.trim_end_matches('<');
    if let Some((surname, given)) = s.split_once("<<") {
        return (text(surname), text(given));
    }
    // OCR reads a "<<" after a narrow letter as "K<" ("ROSSI<<BIANCA" becomes "ROSSIK<BIANCA"). A name
    // field without any "<<" is otherwise a single name, which is rare, so prefer the split.
    match s.split_once("K<") {
        Some((surname, given)) if !surname.is_empty() && !given.is_empty() => (text(surname), text(given)),
        _ => (text(s), String::new()),
    }
}

fn repaired(line: &str, ranges: &[std::ops::Range<usize>], repair: fn(&str) -> String) -> String {
    let mut out: Vec<char> = line.chars().collect();
    for r in ranges {
        let fixed: Vec<char> = repair(&line[r.clone()]).chars().collect();
        out[r.clone()].copy_from_slice(&fixed);
    }
    out.into_iter().collect()
}

/// Repairs digit-only positions (given as ranges) of a line in place.
fn with_digits(line: &str, ranges: &[std::ops::Range<usize>]) -> String {
    repaired(line, ranges, repair_digits)
}

/// Repairs letter-only positions (given as ranges) of a line in place.
fn with_letters(line: &str, ranges: &[std::ops::Range<usize>]) -> String {
    repaired(line, ranges, repair_letters)
}

fn parse_lines(format: MrzFormat, lines: &[String], today: Date) -> MrzResult {
    let mut checks = MrzChecks {
        document_number: false,
        personal_number: true,
        birth_date: false,
        expiry_date: false,
        composite: false,
    };
    let (code, country, number, nationality, birth, sex, expiry, optional, name_field);
    // The lines as read, with the repairs below applied: what `raw` reports.
    let repaired_lines: Vec<String>;
    match format {
        MrzFormat::Td3 | MrzFormat::Td2 => {
            let len = lines[0].len();
            // Line 1 is document code, issuing country and names: letters and fillers throughout.
            let l1 = with_letters(&lines[0], std::slice::from_ref(&(0..len)));
            let l1 = &l1;
            let mut digit_ranges = vec![9..10, 13..20, 21..28, len - 1..len];
            if format == MrzFormat::Td3 {
                digit_ranges.push(42..43);
            }
            // Nationality (10..13) is not covered by any check digit.
            let l2 = with_letters(
                &with_digits(&lines[1], &digit_ranges),
                std::slice::from_ref(&(10..13)),
            );
            let l2 = l2.as_str();
            checks.document_number = check(&l2[0..9], l2.as_bytes()[9] as char);
            checks.birth_date = check(&l2[13..19], l2.as_bytes()[19] as char);
            checks.expiry_date = check(&l2[21..27], l2.as_bytes()[27] as char);
            let composite_src = if format == MrzFormat::Td3 {
                // Personal number has its own check digit at 42.
                checks.personal_number = check_optional(&l2[28..42], l2.as_bytes()[42] as char);
                format!("{}{}{}", &l2[0..10], &l2[13..20], &l2[21..43])
            } else {
                format!("{}{}{}", &l2[0..10], &l2[13..20], &l2[21..35])
            };
            checks.composite = check(&composite_src, l2.as_bytes()[len - 1] as char);
            code = text(&l1[0..2]);
            country = text(&l1[2..5]);
            name_field = l1[5..].to_string();
            number = text(&l2[0..9]);
            nationality = text(&l2[10..13]);
            birth = l2[13..19].to_string();
            sex = l2[20..21].to_string();
            expiry = l2[21..27].to_string();
            // TD3: optional 28..42 + its check digit at 42; TD2: optional 28..35.
            let optional_end = if format == MrzFormat::Td3 { 42 } else { 35 };
            optional = text(&l2[28..optional_end]);
            repaired_lines = vec![l1.clone(), l2.to_string()];
        }
        MrzFormat::Td1 => {
            // Index 14 is the document-number check digit (or '<' for long numbers, left unchanged).
            // Document code and issuing country (0..5) are letters; so are nationality and the name line.
            let mut l1 = with_letters(&lines[0], std::slice::from_ref(&(0..5)));
            l1.replace_range(14..15, &repair_digits(&lines[0][14..15]));
            let l1 = &l1;
            let l2 = with_letters(
                &with_digits(&lines[1], &[0..7, 8..15, 29..30]),
                std::slice::from_ref(&(15..18)),
            );
            let l2 = l2.as_str();
            let l3 = repair_letters(&lines[2]);
            let mut doc = l1[5..14].to_string();
            let mut doc_check = l1.as_bytes()[14] as char;
            let mut opt1 = l1[15..30].to_string();
            if doc_check == '<' {
                // Long document number: continues in optional data, last char is the check digit.
                let ext = opt1.trim_end_matches('<');
                if let Some(last) = ext.chars().last() {
                    doc.push_str(&ext[..ext.len() - 1]);
                    doc_check = last;
                    opt1 = String::new();
                }
            }
            checks.document_number = check(&doc, doc_check);
            checks.birth_date = check(&l2[0..6], l2.as_bytes()[6] as char);
            checks.expiry_date = check(&l2[8..14], l2.as_bytes()[14] as char);
            let composite_src = format!("{}{}{}{}", &l1[5..30], &l2[0..7], &l2[8..15], &l2[18..29]);
            checks.composite = check(&composite_src, l2.as_bytes()[29] as char);
            code = text(&l1[0..2]);
            country = text(&l1[2..5]);
            number = text(&doc);
            nationality = text(&l2[15..18]);
            birth = l2[0..6].to_string();
            sex = l2[7..8].to_string();
            expiry = l2[8..14].to_string();
            optional = [text(&opt1), text(&l2[18..29])]
                .into_iter()
                .filter(|s| !s.is_empty())
                .collect::<Vec<_>>()
                .join(" ");
            repaired_lines = vec![l1.clone(), l2.to_string(), l3.clone()];
            name_field = l3;
        }
    }
    let (surname, given_names) = names(&name_field);
    let valid = checks.document_number
        && checks.personal_number
        && checks.birth_date
        && checks.expiry_date
        && checks.composite;
    MrzResult {
        format,
        document_code: code,
        issuing_country: country,
        surname,
        given_names,
        document_number: number,
        nationality,
        birth_date: yymmdd(&birth, true, today),
        sex: if sex == "<" { "X".into() } else { sex },
        expiry_date: yymmdd(&expiry, false, today),
        optional_data: optional,
        checks,
        valid,
        raw: repaired_lines.join("\n"),
    }
}

fn clean_line(line: &str) -> String {
    line.to_uppercase()
        // Chinese OCR reads the filler as the kana "く" (or a full-width bracket).
        .replace(['«', '‹', 'く', '〈', '＜'], "<")
        .chars()
        .filter(|c| c.is_ascii_uppercase() || c.is_ascii_digit() || *c == '<')
        .collect()
}

/// Finds and parses an MRZ anywhere in OCR output (or a pasted MRZ).
/// Returns the candidate with the most passing check digits; callers must still
/// show the result to the user for confirmation unless `valid` is true.
pub fn parse_mrz(text: &str, today: Date) -> Option<MrzResult> {
    let all: Vec<String> = text.lines().map(clean_line).filter(|l| !l.is_empty()).collect();
    // Full-length lines form the windows; shorter lines are OCR noise, except a TD1 name line (below).
    let full: Vec<usize> = (0..all.len()).filter(|&i| all[i].len() >= 26).collect();
    let mut candidates: Vec<(MrzFormat, Vec<&str>)> = Vec::new();
    for format in [MrzFormat::Td3, MrzFormat::Td2, MrzFormat::Td1] {
        for window in full.windows(format.shape().0) {
            candidates.push((format, window.iter().map(|&i| all[i].as_str()).collect()));
        }
    }
    // OCR often drops many fillers from a TD1 name line (the last line, without check digits): take the
    // longest name-like short line (letters and "<<") among the few right after line 2.
    for pair in full.windows(2) {
        let name = all[pair[1] + 1..]
            .iter()
            .take_while(|l| l.len() < 26)
            .take(3)
            .filter(|l| l.contains("<<") && l.chars().any(|c| c.is_ascii_alphabetic()))
            .max_by_key(|l| l.len());
        if let Some(name) = name {
            candidates.push((MrzFormat::Td1, vec![&all[pair[0]], &all[pair[1]], name]));
        }
    }
    let mut best: Option<((usize, bool), MrzResult)> = None;
    for (format, lines) in candidates {
        let width = format.shape().1;
        let name_line = if format == MrzFormat::Td1 { 2 } else { 0 };
        // OCR frequently drops trailing fillers; tolerate a few missing characters (any number on a
        // TD1 name line found above). A fully populated line may have no fillers, but every MRZ has some.
        let shape_ok = lines.iter().enumerate().all(|(i, l)| {
            l.len() <= width && (l.len() + 4 >= width || (format == MrzFormat::Td1 && i == name_line))
        });
        if !shape_ok || !lines.iter().any(|l| l.contains('<')) {
            continue;
        }
        let padded: Vec<String> = lines.iter().map(|l| format!("{l:<<width$}")).collect();
        let result = parse_lines(format, &padded, today);
        let c = &result.checks;
        let passed = [
            c.document_number,
            c.personal_number,
            c.birth_date,
            c.expiry_date,
            c.composite,
        ]
        .iter()
        .filter(|b| **b)
        .count();
        // Most passing check digits, then a name line with its "<<" separator; the first wins ties.
        let score = (passed, lines[name_line].contains("<<"));
        if best.as_ref().is_none_or(|(b, _)| score > *b) {
            best = Some((score, result));
        }
    }
    best.map(|(_, r)| r)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn today() -> Date {
        Date::new(2026, 1, 1).unwrap()
    }

    // ICAO 9303 specimen data (fictional "Utopia").
    const TD3: &str =
        "P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<<<<\nL898902C36UTO7408122F1204159ZE184226B<<<<<10";
    const TD1: &str =
        "I<UTOD231458907<<<<<<<<<<<<<<<\n7408122F1204159UTO<<<<<<<<<<<6\nERIKSSON<<ANNA<MARIA<<<<<<<<<<";
    const TD2: &str = "I<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<\nD231458907UTO7408122F1204159<<<<<<<6";

    #[test]
    fn check_digits() {
        assert_eq!(check_digit("L898902C3"), Some(6));
        assert_eq!(check_digit("740812"), Some(2));
        assert_eq!(check_digit("120415"), Some(9));
        assert_eq!(check_digit("<<<"), Some(0));
        assert_eq!(check_digit("a"), None);
    }

    #[test]
    fn td3_passport() {
        let r = parse_mrz(TD3, today()).unwrap();
        assert_eq!(r.format, MrzFormat::Td3);
        assert!(r.valid, "{:?}", r.checks);
        assert_eq!(r.document_code, "P");
        assert_eq!(r.issuing_country, "UTO");
        assert_eq!(r.surname, "ERIKSSON");
        assert_eq!(r.given_names, "ANNA MARIA");
        assert_eq!(r.document_number, "L898902C3");
        assert_eq!(r.birth_date, Date::new(1974, 8, 12));
        assert_eq!(r.expiry_date, Date::new(2012, 4, 15));
        assert_eq!(r.sex, "F");
        assert_eq!(r.optional_data, "ZE184226B");
    }

    #[test]
    fn td1_and_td2() {
        let r = parse_mrz(TD1, today()).unwrap();
        assert_eq!(r.format, MrzFormat::Td1);
        assert!(r.valid, "{:?}", r.checks);
        assert_eq!(r.document_number, "D23145890");
        assert_eq!(r.surname, "ERIKSSON");
        let r = parse_mrz(TD2, today()).unwrap();
        assert_eq!(r.format, MrzFormat::Td2);
        assert!(r.valid, "{:?}", r.checks);
        assert_eq!(r.nationality, "UTO");
    }

    #[test]
    fn finds_mrz_in_noisy_ocr() {
        let ocr = "PASSPORT\nUtopia\nSurname / Nom\nERIKSSON\np<utoeriksson«anna<maria<<<<<<<<<<<<<<<<<<<\nL898902C36UT07408122F12O4159ZE184226B<<<<<10\n";
        let r = parse_mrz(ocr, today()).unwrap();
        // Name separator was misread as a single '«' so given names merge into the surname.
        assert_eq!(r.document_number, "L898902C3");
        assert_eq!(r.birth_date, Date::new(1974, 8, 12));
        assert!(r.checks.expiry_date, "O in the date is repaired to 0");
        assert_eq!(r.nationality, "UTO", "0 in the nationality is repaired to O");
    }

    #[test]
    fn name_separator_misread_as_k() {
        let r = parse_mrz(&TD1.replace("ERIKSSON<<ANNA", "ERIKSSONK<ANNA"), today()).unwrap();
        assert_eq!(
            (r.surname.as_str(), r.given_names.as_str()),
            ("ERIKSSON", "ANNA MARIA")
        );
        // A real K before a single filler is part of the name when the separator is there.
        assert_eq!(
            names("VAN<DIJK<<MARK<JAN"),
            ("VAN DIJK".into(), "MARK JAN".into())
        );
        assert_eq!(names("ERIK<<<<"), ("ERIK".into(), String::new()));
    }

    #[test]
    fn digits_read_in_letter_only_fields_are_repaired() {
        // Country codes, document code and names never contain digits; no check digit covers them.
        let ocr = TD3
            .replace("P<UTOERIKSSON", "P<UT0ER1KSS0N")
            .replace("6UTO7408122", "6UT07408122");
        let r = parse_mrz(&ocr, today()).unwrap();
        assert!(r.valid, "{:?}", r.checks);
        assert_eq!(r.issuing_country, "UTO");
        assert_eq!(r.nationality, "UTO");
        assert_eq!(r.surname, "ERIKSSON");
        assert_eq!(r.raw, TD3, "a zone reported as verified is the repaired one");

        let ocr = TD1
            .replace("I<UTOD23145890", "1<UT0D23145890")
            .replace("9UTO<<", "9UT0<<")
            .replace("ERIKSSON<<ANNA", "ER1KSS0N<<ANNA");
        let r = parse_mrz(&ocr, today()).unwrap();
        assert!(r.valid, "{:?}", r.checks);
        assert_eq!(r.document_code, "I");
        assert_eq!(r.issuing_country, "UTO");
        assert_eq!(r.nationality, "UTO");
        assert_eq!(r.surname, "ERIKSSON");
        assert_eq!(
            r.document_number, "D23145890",
            "digits in the number are left alone"
        );
        assert_eq!(r.raw, TD1);
    }

    #[test]
    fn tolerates_dropped_fillers() {
        let r = parse_mrz(
            "P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<\nL898902C36UTO7408122F1204159ZE184226B<<<<<10",
            today(),
        )
        .unwrap();
        assert!(r.valid);
    }

    #[test]
    fn td1_short_fragment_never_replaces_the_name_line() {
        let (l12, l3) = TD1.rsplit_once('\n').unwrap();
        let r = parse_mrz(&format!("{l12}\nMARIA<<\n{l3}"), today()).unwrap();
        assert_eq!(r.surname, "ERIKSSON");
        // Short name line followed by noise: the longest name candidate wins.
        let r = parse_mrz(&format!("{l12}\nERIKSSON<<ANNA<MARIA<\nA<<"), today()).unwrap();
        assert_eq!(r.given_names, "ANNA MARIA");
    }

    #[test]
    fn td1_with_split_line_and_short_name_line() {
        // Shape of a real ID-card scan: Vision splits filler runs into pieces and drops some
        // fillers, so line 2 has a gap and the name line is far shorter than 30.
        let ocr = "If found, return to the issuing authority\nI<UTOD231458907<<<<<<<<<<<<<<<\n7408122F1204159UTO<<<< <<<<<<<6\nERIKSSON<<ANNA<MARIA< <";
        let r = parse_mrz(ocr, today()).unwrap();
        assert_eq!(r.format, MrzFormat::Td1);
        assert!(r.valid, "{:?}", r.checks);
        assert_eq!(r.surname, "ERIKSSON");
        assert_eq!(r.given_names, "ANNA MARIA");
    }

    #[test]
    fn short_noise_between_mrz_lines_is_ignored() {
        let (l1, l2) = TD3.split_once('\n').unwrap();
        for noise in ["1", "<<", "<< <", "MARIA<<"] {
            let r = parse_mrz(&format!("{l1}\n{noise}\n{l2}"), today()).unwrap();
            assert!(r.valid, "{noise:?}: {:?}", r.checks);
            assert_eq!(r.surname, "ERIKSSON", "{noise:?} must not become the name line");
        }
    }

    #[test]
    fn detects_tampering() {
        let bad = TD3.replace("L898902C3", "L898902C4");
        let r = parse_mrz(&bad, today()).unwrap();
        assert!(!r.valid);
        assert!(!r.checks.document_number);
        assert!(r.checks.birth_date);
    }

    /// Builds a line-2 body followed by its check digit.
    fn with_check(s: &str) -> String {
        format!("{s}{}", check_digit(s).unwrap())
    }

    #[test]
    fn td3_line_without_fillers() {
        let doc = with_check("AB1234567");
        let dob = with_check("900101");
        let exp = with_check("300101");
        let personal = with_check("PERSONALNUMBER");
        let composite = check_digit(&format!("{doc}{dob}{exp}{personal}")).unwrap();
        let l2 = format!("{doc}UTO{dob}F{exp}{personal}{composite}");
        assert_eq!(l2.len(), 44);
        assert!(!l2.contains('<'));
        let l1 = format!("{:<<44}", "P<UTOSAMPLE<<SAM");
        let r = parse_mrz(&format!("{l1}\n{l2}"), today()).unwrap();
        assert!(r.valid, "{:?}", r.checks);
        assert_eq!(r.optional_data, "PERSONALNUMBER");
    }

    #[test]
    fn td2_keeps_full_optional_data() {
        let doc = with_check("D23145890");
        let dob = with_check("740812");
        let exp = with_check("120415");
        let composite = check_digit(&format!("{doc}{dob}{exp}ABCDEFG")).unwrap();
        let l2 = format!("{doc}UTO{dob}F{exp}ABCDEFG{composite}");
        assert_eq!(l2.len(), 36);
        let r = parse_mrz(&format!("I<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<\n{l2}"), today()).unwrap();
        assert_eq!(r.format, MrzFormat::Td2);
        assert!(r.valid, "{:?}", r.checks);
        assert_eq!(r.optional_data, "ABCDEFG");
    }

    #[test]
    fn birth_century_uses_the_full_date() {
        let today = Date::new(2026, 6, 15).unwrap();
        assert_eq!(yymmdd("261231", true, today), Date::new(1926, 12, 31));
        assert_eq!(yymmdd("260101", true, today), Date::new(2026, 1, 1));
        assert_eq!(yymmdd("740812", true, today), Date::new(1974, 8, 12));
        assert_eq!(yymmdd("300101", false, today), Date::new(2030, 1, 1));
    }

    #[test]
    fn personal_number_check_is_separate() {
        // Corrupt only the personal number: the document number stays verified.
        let bad = TD3.replace("ZE184226B", "ZE184226C");
        let r = parse_mrz(&bad, today()).unwrap();
        assert!(r.checks.document_number);
        assert!(!r.checks.personal_number);
        assert!(!r.valid);
    }

    #[test]
    fn repairs_ocr_letters_in_every_check_digit() {
        // '6' at index 9 read as 'G', '1' at index 42 read as 'I'.
        let mut l2: Vec<char> = TD3.lines().nth(1).unwrap().chars().collect();
        l2[9] = 'G';
        l2[42] = 'I';
        let ocr = format!(
            "{}\n{}",
            TD3.lines().next().unwrap(),
            l2.iter().collect::<String>()
        );
        assert!(parse_mrz(&ocr, today()).unwrap().valid);
    }

    #[test]
    fn dropped_mandatory_check_digit_is_not_valid() {
        // OCR lost the final composite digit; padding fills it with '<'.
        let r = parse_mrz(TD3.trim_end_matches('0'), today()).unwrap();
        assert!(!r.checks.composite);
        assert!(!r.valid);
        // An empty personal number with a '<' check digit is fine.
        let empty = "P<UTOERIKSSON<<ANNA<MARIA<<<<<<<<<<<<<<<<<<<";
        let doc = "L898902C36UTO7408122F1204159";
        let composite = check_digit(&format!(
            "{}{}{}",
            &doc[0..10],
            &doc[13..20],
            &format!("{}{}", &doc[21..28], "<".repeat(15))
        ))
        .unwrap();
        let r = parse_mrz(&format!("{empty}\n{doc}{}{composite}", "<".repeat(15)), today()).unwrap();
        assert!(r.checks.personal_number);
        assert!(r.valid, "{:?}", r.checks);
    }

    #[test]
    fn prefers_fully_valid_candidate() {
        // Same composite, but the personal-number check fails; it comes first in the text.
        let bad = TD3.replace("ZE184226B<<<<<10", "YE184226B<<<<<80");
        let alone = parse_mrz(&bad, today()).unwrap();
        assert!(
            alone.checks.composite && !alone.checks.personal_number,
            "{:?}",
            alone.checks
        );
        let r = parse_mrz(&format!("{bad}\n{TD3}"), today()).unwrap();
        assert!(r.valid, "{:?}", r.checks);
        assert_eq!(r.optional_data, "ZE184226B");
    }

    #[test]
    fn rejects_non_mrz() {
        assert!(parse_mrz("hello world\nnothing here", today()).is_none());
        assert!(parse_mrz("", today()).is_none());
    }
}
