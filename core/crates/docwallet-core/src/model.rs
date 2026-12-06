//! Portable, versioned DTOs for exchanging wallet contents between clients
//! (backup files today; other platforms later). Field values here are plaintext,
//! so serialized output must be encrypted by the caller before it leaves memory.

use crate::date::Date;
use crate::template::{DocumentType, FieldKind, Sensitivity};
use serde::{Deserialize, Serialize};

pub const SCHEMA_VERSION: u32 = 1;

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

/// Creation/modification times in Unix seconds.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Lifecycle {
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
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
    pub attachments: Vec<AttachmentDto>,
    pub lifecycle: Lifecycle,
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
                attachments: vec![AttachmentDto {
                    id: "a1".into(),
                    kind: AttachmentKind::Pdf,
                    label: Some("Front".into()),
                }],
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
        assert_eq!(serde_json::from_str::<WalletDto>(&json).unwrap(), w);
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
}
