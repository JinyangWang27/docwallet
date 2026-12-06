//! Portable, versioned DTOs for exchanging wallet contents between clients
//! (backup files today; other platforms later). Field values here are plaintext,
//! so serialized output must be encrypted by the caller before it leaves memory.

use crate::date::Date;
use crate::template::{DocumentType, FieldKind, Sensitivity};
use crate::version::{normalize_language_tag, normalize_version_label, VersionKind};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

/// 2: a document's attachments are grouped into versions (`DocumentDto::versions`). Schema 1 had a flat
/// `attachments` list on the document; reading one turns it into a single version (see `legacy_version`).
pub const SCHEMA_VERSION: u32 = 2;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersonDto {
    pub id: String,
    pub display_name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notes: Option<String>,
    /// Other names for the same person (e.g. after combining two people), used to match scans.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub aliases: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FieldDto {
    pub key: String,
    pub label: String,
    pub kind: FieldKind,
    pub sensitivity: Sensitivity,
    pub protected: bool,
    pub value: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AttachmentKind {
    Image,
    Pdf,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AttachmentDto {
    pub id: String,
    pub kind: AttachmentKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
}

/// One set of pages of a document (see `crate::version`). Holds no fields, dates or expiry of its own.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VersionDto {
    pub id: String,
    pub kind: VersionKind,
    /// A BCP 47 tag (`zh`, `ar`, `en-GB`), or `None` when not set.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub language: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    /// Position among the document's versions, from 0.
    pub sort_index: u32,
    /// Pages in order.
    pub attachments: Vec<AttachmentDto>,
}

/// The migration rule for documents from before versions (schema 1, and app data stored before versions):
/// all of a document's attachments, in their order, become one version of kind Original with no language
/// and no label, at position 0, whose id is the document's own id. A document without attachments gets
/// that version too, empty, so every document has at least one version.
pub fn legacy_version(document_id: &str, attachments: Vec<AttachmentDto>) -> VersionDto {
    VersionDto {
        id: document_id.to_string(),
        kind: VersionKind::Original,
        language: None,
        label: None,
        sort_index: 0,
        attachments,
    }
}

/// Creation/modification times in Unix seconds.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Lifecycle {
    pub created_at: i64,
    pub updated_at: i64,
}

/// Reads both shapes: schema 2 (`versions`) and schema 1 (a flat `attachments` list, see `legacy_version`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(from = "DocumentDtoWire")]
pub struct DocumentDto {
    pub id: String,
    pub document_type: DocumentType,
    pub holder_id: String,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub issue_date: Option<Date>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expiry_date: Option<Date>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reminder_days: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notes: Option<String>,
    pub fields: Vec<FieldDto>,
    /// Never empty after decoding; in order of `sort_index`.
    pub versions: Vec<VersionDto>,
    pub lifecycle: Lifecycle,
}

/// What a document looks like on the wire, in either schema.
#[derive(Deserialize)]
struct DocumentDtoWire {
    id: String,
    document_type: DocumentType,
    holder_id: String,
    title: String,
    #[serde(default)]
    issue_date: Option<Date>,
    #[serde(default)]
    expiry_date: Option<Date>,
    #[serde(default)]
    reminder_days: Option<u32>,
    #[serde(default)]
    notes: Option<String>,
    fields: Vec<FieldDto>,
    /// Schema 1 only. Ignored when `versions` has any.
    #[serde(default)]
    attachments: Vec<AttachmentDto>,
    #[serde(default)]
    versions: Vec<VersionDto>,
    lifecycle: Lifecycle,
}

impl From<DocumentDtoWire> for DocumentDto {
    fn from(w: DocumentDtoWire) -> Self {
        let versions = if w.versions.is_empty() {
            vec![legacy_version(&w.id, w.attachments)]
        } else {
            normalize_versions(w.versions)
        };
        DocumentDto {
            id: w.id,
            document_type: w.document_type,
            holder_id: w.holder_id,
            title: w.title,
            issue_date: w.issue_date,
            expiry_date: w.expiry_date,
            reminder_days: w.reminder_days,
            notes: w.notes,
            fields: w.fields,
            versions,
            lifecycle: w.lifecycle,
        }
    }
}

/// Backups are untrusted input: versions come back in `sort_index` order (ties keep file order), numbered
/// from 0, with a well-formed language or none and a normalized label. An attachment listed in an earlier
/// version is dropped from later ones, so a page belongs to exactly one version.
fn normalize_versions(mut versions: Vec<VersionDto>) -> Vec<VersionDto> {
    versions.sort_by_key(|v| v.sort_index);
    let mut seen = HashSet::new();
    for (i, v) in versions.iter_mut().enumerate() {
        v.sort_index = i as u32;
        v.language = v.language.as_deref().and_then(normalize_language_tag);
        v.label = v.label.as_deref().and_then(normalize_version_label);
        v.attachments.retain(|a| seen.insert(a.id.clone()));
    }
    versions
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WalletDto {
    pub schema_version: u32,
    pub people: Vec<PersonDto>,
    pub documents: Vec<DocumentDto>,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> WalletDto {
        WalletDto {
            schema_version: SCHEMA_VERSION,
            people: vec![PersonDto {
                id: "p1".into(),
                display_name: "Sam Sample".into(),
                notes: None,
                aliases: vec!["SAMPLE SAM".into()],
            }],
            documents: vec![DocumentDto {
                id: "d1".into(),
                document_type: DocumentType::Passport,
                holder_id: "p1".into(),
                title: "Passport".into(),
                issue_date: Date::new(2020, 1, 2),
                expiry_date: Date::new(2030, 1, 1),
                reminder_days: Some(30),
                notes: None,
                fields: vec![FieldDto {
                    key: "document_number".into(),
                    label: "Passport number".into(),
                    kind: FieldKind::DocumentNumber,
                    sensitivity: Sensitivity::HighlySensitive,
                    protected: true,
                    value: "X0000000".into(),
                }],
                versions: vec![
                    VersionDto {
                        id: "v1".into(),
                        kind: VersionKind::Original,
                        language: Some("zh".into()),
                        label: None,
                        sort_index: 0,
                        attachments: vec![AttachmentDto {
                            id: "a1".into(),
                            kind: AttachmentKind::Pdf,
                            label: Some("Front".into()),
                        }],
                    },
                    VersionDto {
                        id: "v2".into(),
                        kind: VersionKind::Translation,
                        language: Some("ar".into()),
                        label: Some("Legal translation".into()),
                        sort_index: 1,
                        attachments: vec![AttachmentDto {
                            id: "a2".into(),
                            kind: AttachmentKind::Image,
                            label: None,
                        }],
                    },
                ],
                lifecycle: Lifecycle {
                    created_at: 1_700_000_000,
                    updated_at: 1_700_000_100,
                },
            }],
        }
    }

    #[test]
    fn json_round_trip() {
        let w = sample();
        let json = serde_json::to_string(&w).unwrap();
        assert!(json.contains("\"expiry_date\":\"2030-01-01\""));
        assert!(json.contains("\"document_type\":\"passport\""));
        assert!(json.contains("\"sensitivity\":\"highly_sensitive\""));
        assert!(json.contains("\"kind\":\"translation\""));
        assert!(json.contains("\"language\":\"ar\""));
        assert_eq!(serde_json::from_str::<WalletDto>(&json).unwrap(), w);
        // The document has no flat attachment list any more: pages are only inside versions.
        let doc: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert!(doc["documents"][0].get("attachments").is_none());
        assert_eq!(doc["documents"][0]["versions"][1]["attachments"][0]["id"], "a2");
    }

    /// A schema 1 backup, as written by builds before versions.
    const SCHEMA_1: &str = r#"{"schema_version":1,"people":[{"id":"p1","display_name":"Sam"}],
        "documents":[{"id":"d1","document_type":"marriage_certificate","holder_id":"p1","title":"Marriage",
        "fields":[],"attachments":[{"id":"a1","kind":"image","label":"Front"},{"id":"a2","kind":"pdf"}],
        "lifecycle":{"created_at":1,"updated_at":2}},
        {"id":"d2","document_type":"passport","holder_id":"p1","title":"Passport","fields":[],
        "attachments":[],"lifecycle":{"created_at":1,"updated_at":2}}]}"#;

    #[test]
    fn schema_1_attachments_become_one_original_version() {
        let w: WalletDto = serde_json::from_str(SCHEMA_1).unwrap();
        assert_eq!(w.schema_version, 1, "the version read is reported as it was");
        let d1 = &w.documents[0];
        assert_eq!(d1.versions.len(), 1);
        let v = &d1.versions[0];
        assert_eq!(v, &legacy_version("d1", v.attachments.clone()));
        assert_eq!(v.id, "d1");
        assert_eq!(v.kind, VersionKind::Original);
        assert_eq!(
            (v.language.as_deref(), v.label.as_deref(), v.sort_index),
            (None, None, 0)
        );
        let ids: Vec<_> = v.attachments.iter().map(|a| a.id.as_str()).collect();
        assert_eq!(ids, ["a1", "a2"], "order kept");
        // Without attachments there is still one (empty) version.
        assert_eq!(w.documents[1].versions, vec![legacy_version("d2", vec![])]);
        // Written again, it is a schema 2 document.
        let again = serde_json::to_string(&w).unwrap();
        let doc: serde_json::Value = serde_json::from_str(&again).unwrap();
        assert!(doc["documents"][0].get("attachments").is_none());
        assert_eq!(doc["documents"][0]["versions"][0]["kind"], "original");
        assert_eq!(serde_json::from_str::<WalletDto>(&again).unwrap(), w);
    }

    #[test]
    fn versions_from_a_file_are_normalized() {
        let json = r#"{"id":"d","document_type":"other","holder_id":"p","title":"T","fields":[],
            "attachments":[{"id":"legacy","kind":"image"}],
            "versions":[
              {"id":"b","kind":"translation","language":"AR","label":"  Legal   copy ","sort_index":7,
               "attachments":[{"id":"a1","kind":"image"},{"id":"a3","kind":"image"}]},
              {"id":"a","kind":"original","language":"not a tag!","label":"   ","sort_index":3,
               "attachments":[{"id":"a1","kind":"image"},{"id":"a2","kind":"pdf"}]}],
            "lifecycle":{"created_at":0,"updated_at":0}}"#;
        let d: DocumentDto = serde_json::from_str(json).unwrap();
        let ids: Vec<_> = d.versions.iter().map(|v| (v.id.as_str(), v.sort_index)).collect();
        assert_eq!(ids, [("a", 0), ("b", 1)], "sorted and renumbered");
        assert_eq!(d.versions[0].language, None, "malformed language dropped");
        assert_eq!(d.versions[0].label, None);
        assert_eq!(d.versions[1].language.as_deref(), Some("ar"));
        assert_eq!(d.versions[1].label.as_deref(), Some("Legal copy"));
        let pages: Vec<Vec<&str>> = d
            .versions
            .iter()
            .map(|v| v.attachments.iter().map(|a| a.id.as_str()).collect())
            .collect();
        assert_eq!(
            pages,
            [vec!["a1", "a2"], vec!["a3"]],
            "a page belongs to one version only"
        );
        assert!(
            !d.versions
                .iter()
                .any(|v| v.attachments.iter().any(|a| a.id == "legacy")),
            "the schema 1 list is ignored when versions are present"
        );
        let unknown = json.replace("\"translation\"", "\"notarised\"");
        assert!(
            serde_json::from_str::<DocumentDto>(&unknown).is_err(),
            "unknown kinds are refused"
        );
    }

    #[test]
    fn rejects_invalid_dates_and_tolerates_missing_optionals() {
        let bad = serde_json::to_string(&sample())
            .unwrap()
            .replace("2030-01-01", "2030-02-30");
        assert!(serde_json::from_str::<WalletDto>(&bad).is_err());
        let minimal = r#"{"id":"p","display_name":"A"}"#;
        let person = serde_json::from_str::<PersonDto>(minimal).unwrap();
        assert_eq!(person.notes, None);
        assert!(person.aliases.is_empty(), "backups without aliases still load");
    }

    #[test]
    fn every_document_type_round_trips() {
        for t in DocumentType::ALL {
            let mut w = sample();
            w.documents[0].document_type = t;
            let json = serde_json::to_string(&w).unwrap();
            assert_eq!(serde_json::from_str::<WalletDto>(&json).unwrap(), w, "{t:?}");
        }
    }
}
