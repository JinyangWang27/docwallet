//! Versions of one document: the same facts on several sets of pages, e.g. a marriage certificate, the
//! attestation stickers on it and a legal translation. A version is pages plus a kind, an optional language
//! and an optional short label. Fields, dates and reminders stay on the document and are shared by every
//! version; versions never expire.

use serde::{Deserialize, Serialize};

/// What a set of pages is, relative to the document it belongs to.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum VersionKind {
    Original,
    Attestation,
    Translation,
    CertifiedCopy,
    Other,
}

impl VersionKind {
    /// In the order they are offered.
    pub const ALL: [VersionKind; 5] = [
        VersionKind::Original,
        VersionKind::Attestation,
        VersionKind::Translation,
        VersionKind::CertifiedCopy,
        VersionKind::Other,
    ];

    /// The stable name stored on disk and in backups (the same as the serde name). Never change one.
    pub fn persistence_name(self) -> &'static str {
        match self {
            VersionKind::Original => "original",
            VersionKind::Attestation => "attestation",
            VersionKind::Translation => "translation",
            VersionKind::CertifiedCopy => "certified_copy",
            VersionKind::Other => "other",
        }
    }

    pub fn from_persistence_name(name: &str) -> Option<VersionKind> {
        VersionKind::ALL
            .into_iter()
            .find(|k| k.persistence_name() == name)
    }

    /// Whether text read from pages added to a saved document's version of this kind may fill the document's
    /// empty fields. Only an original or a certified copy carries the document's own text in its own
    /// language; a translation, an attestation sticker or anything else never fills fields and never
    /// changes the type.
    pub fn reads_for_suggestions(self) -> bool {
        matches!(self, VersionKind::Original | VersionKind::CertifiedCopy)
    }
}

/// Languages offered first when choosing a version's language (BCP 47 tags): the app's own languages,
/// Arabic, and other languages documents are commonly issued or translated in. Anything else is chosen
/// from the full list.
pub const DOCUMENT_LANGUAGES: [&str; 15] = [
    "en", "zh", "ar", "fr", "de", "es", "ru", "pt", "it", "ja", "ko", "hi", "ur", "fa", "tr",
];

/// Longest version label kept, in characters.
pub const MAX_VERSION_LABEL_CHARS: usize = 40;

/// A well-formed BCP 47 tag in canonical case (`zh-Hans-CN`, `ar`, `sr-Latn`), or `None` for anything else.
/// `_` is accepted as a separator (`zh_CN`, as some locale identifiers use). Only the syntax is checked: a
/// language subtag of 2–3 letters, then script (4 letters), region (2 letters or 3 digits), variants and
/// extensions of up to 8 letters or digits.
pub fn normalize_language_tag(tag: &str) -> Option<String> {
    let tag = tag.trim();
    if tag.is_empty() || tag.len() > 35 {
        return None;
    }
    let mut parts = tag.split(['-', '_']);
    let language = parts.next()?;
    if !(2..=3).contains(&language.len()) || !language.chars().all(|c| c.is_ascii_alphabetic()) {
        return None;
    }
    let mut out = language.to_ascii_lowercase();
    // Once a singleton (extension or private use) starts, the rest is kept in lower case.
    let mut in_extension = false;
    let mut needs_subtag = false;
    for (i, part) in parts.enumerate() {
        if part.is_empty() || part.len() > 8 || !part.chars().all(|c| c.is_ascii_alphanumeric()) {
            return None;
        }
        out.push('-');
        let letters = part.chars().all(|c| c.is_ascii_alphabetic());
        let digits = part.chars().all(|c| c.is_ascii_digit());
        if part.len() == 1 || in_extension {
            needs_subtag = part.len() == 1;
            in_extension = true;
            out.push_str(&part.to_ascii_lowercase());
        } else if i == 0 && part.len() == 4 && letters {
            let mut chars = part.chars();
            out.extend(chars.next().map(|c| c.to_ascii_uppercase()));
            out.push_str(&chars.as_str().to_ascii_lowercase());
        } else if (part.len() == 2 && letters) || (part.len() == 3 && digits) {
            out.push_str(&part.to_ascii_uppercase());
        } else if part.len() >= 4 {
            out.push_str(&part.to_ascii_lowercase());
        } else {
            return None;
        }
    }
    // A singleton must be followed by at least one subtag.
    (!needs_subtag).then_some(out)
}

/// A version label as stored: whitespace collapsed, at most `MAX_VERSION_LABEL_CHARS` characters, `None`
/// when empty.
pub fn normalize_version_label(label: &str) -> Option<String> {
    let collapsed = label.split_whitespace().collect::<Vec<_>>().join(" ");
    let cut: String = collapsed.chars().take(MAX_VERSION_LABEL_CHARS).collect();
    let cut = cut.trim_end().to_string();
    (!cut.is_empty()).then_some(cut)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn persistence_names_are_stable_and_match_serde() {
        let names: Vec<_> = VersionKind::ALL.iter().map(|k| k.persistence_name()).collect();
        assert_eq!(
            names,
            [
                "original",
                "attestation",
                "translation",
                "certified_copy",
                "other"
            ]
        );
        for kind in VersionKind::ALL {
            let json = serde_json::to_string(&kind).unwrap();
            assert_eq!(json, format!("\"{}\"", kind.persistence_name()));
            assert_eq!(
                VersionKind::from_persistence_name(kind.persistence_name()),
                Some(kind)
            );
        }
        assert_eq!(VersionKind::from_persistence_name("Original"), None);
        assert_eq!(VersionKind::from_persistence_name(""), None);
    }

    #[test]
    fn only_originals_and_certified_copies_are_read() {
        let read: Vec<_> = VersionKind::ALL
            .into_iter()
            .filter(|k| k.reads_for_suggestions())
            .collect();
        assert_eq!(read, [VersionKind::Original, VersionKind::CertifiedCopy]);
    }

    #[test]
    fn language_tags_are_canonicalized() {
        let n = |s: &str| normalize_language_tag(s);
        assert_eq!(n("ar").as_deref(), Some("ar"));
        assert_eq!(n(" ZH ").as_deref(), Some("zh"));
        assert_eq!(n("zh-hans").as_deref(), Some("zh-Hans"));
        assert_eq!(n("zh_hans_cn").as_deref(), Some("zh-Hans-CN"));
        assert_eq!(n("en-gb").as_deref(), Some("en-GB"));
        assert_eq!(n("es-419").as_deref(), Some("es-419"));
        assert_eq!(n("sr-latn-rs").as_deref(), Some("sr-Latn-RS"));
        assert_eq!(n("de-CH-1996").as_deref(), Some("de-CH-1996"));
        assert_eq!(n("en-x-Legal").as_deref(), Some("en-x-legal"));
        assert_eq!(n("fil").as_deref(), Some("fil"));
        for bad in [
            "", "e", "english", "zh--CN", "zh-", "-zh", "z1", "en-GB!", "ar-x", "en-a", "中文", "en-12",
        ] {
            assert_eq!(n(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn common_languages_are_canonical_and_unique() {
        let mut seen = std::collections::HashSet::new();
        for tag in DOCUMENT_LANGUAGES {
            assert_eq!(normalize_language_tag(tag).as_deref(), Some(tag));
            assert!(seen.insert(tag), "{tag} twice");
        }
        assert!(DOCUMENT_LANGUAGES.contains(&"ar"));
        assert!(DOCUMENT_LANGUAGES.contains(&"en") && DOCUMENT_LANGUAGES.contains(&"zh"));
    }

    #[test]
    fn labels_are_trimmed_collapsed_and_capped() {
        assert_eq!(normalize_version_label("  "), None);
        assert_eq!(
            normalize_version_label("  MOFA \n sticker ").as_deref(),
            Some("MOFA sticker")
        );
        let long = "ج".repeat(60);
        assert_eq!(
            normalize_version_label(&long).unwrap().chars().count(),
            MAX_VERSION_LABEL_CHARS
        );
        let spaced = format!("{} b", "a".repeat(MAX_VERSION_LABEL_CHARS - 1));
        assert_eq!(
            normalize_version_label(&spaced).as_deref(),
            Some("a".repeat(MAX_VERSION_LABEL_CHARS - 1).as_str()),
            "no trailing space where the cut falls"
        );
    }
}
