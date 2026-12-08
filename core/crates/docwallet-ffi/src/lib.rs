//! UniFFI adapter for `docwallet-core`. Keeps the domain crate free of FFI concerns:
//! core types are exported with `uniffi::remote`, dates cross the boundary as `YYYY-MM-DD` strings.

use docwallet_core as core;
use docwallet_core::model::{
    AttachmentDto, AttachmentKind, DocumentDto, FieldDto, Lifecycle, PersonDto, VersionDto, WalletDto,
};
use docwallet_core::{
    Date, DateFieldHint, DocumentCategory, DocumentTemplate, DocumentType, ExpiryStatus, FieldDefinition,
    FieldKind, FieldSuggestion, MrzChecks, MrzFormat, MrzResult, Sensitivity, TripValidity, TypeDetection,
    ValidationIssue, VersionKind,
};

uniffi::setup_scaffolding!("docwallet_core");

/// Named `IsoDate` so Swift does not get a `Date` alias that shadows Foundation.Date.
pub type IsoDate = Date;

uniffi::custom_type!(IsoDate, String, {
    remote,
    lower: |d| d.to_string(),
    try_lift: |s| Date::parse_iso(&s).ok_or_else(|| uniffi::deps::anyhow::anyhow!("invalid date")),
});

#[uniffi::remote(Enum)]
pub enum DocumentType {
    Passport,
    NationalId,
    ResidencePermit,
    Visa,
    DrivingLicence,
    BankCard,
    InsuranceCard,
    BirthCertificate,
    MarriageCertificate,
    Degree,
    PoliceClearance,
    ProfessionalLicence,
    Other,
}

#[uniffi::remote(Enum)]
pub enum DocumentCategory {
    Identity,
    Travel,
    Driving,
    Finance,
    Insurance,
    Civil,
    Education,
    Other,
}

#[uniffi::remote(Enum)]
pub enum FieldKind {
    Text,
    Name,
    Date,
    MonthYear,
    Country,
    DocumentNumber,
    CardNumber,
    Iban,
    Bic,
    Sex,
    Address,
    Phone,
    Mrz,
}

#[uniffi::remote(Enum)]
pub enum Sensitivity {
    Public,
    Sensitive,
    HighlySensitive,
}

#[uniffi::remote(Record)]
pub struct FieldDefinition {
    pub key: String,
    pub label: String,
    pub kind: FieldKind,
    pub sensitivity: Sensitivity,
    pub primary: bool,
}

#[uniffi::remote(Record)]
pub struct DocumentTemplate {
    pub document_type: DocumentType,
    pub category: DocumentCategory,
    pub name: String,
    pub fields: Vec<FieldDefinition>,
    pub issue_date_key: Option<String>,
    pub expiry_date_key: Option<String>,
    pub card_keys: Vec<String>,
}

#[uniffi::remote(Enum)]
pub enum ValidationIssue {
    InvalidDate,
    InvalidMonthYear,
    InvalidCountryCode,
    InvalidCharacters,
    InvalidLength,
    InvalidChecksum,
    InvalidSex,
}

#[uniffi::remote(Enum)]
pub enum ExpiryStatus {
    NoExpiry,
    Valid { days_remaining: i64 },
    ExpiringSoon { days_remaining: i64 },
    Expired { days_ago: i64 },
}

#[uniffi::remote(Enum)]
pub enum TripValidity {
    NoExpiry,
    ExpiredBeforeTrip,
    ShortValidity { days_after_trip: i64 },
    Valid { days_after_trip: i64 },
}

#[uniffi::remote(Enum)]
pub enum MrzFormat {
    Td1,
    Td2,
    Td3,
}

#[uniffi::remote(Record)]
pub struct MrzChecks {
    pub document_number: bool,
    pub personal_number: bool,
    pub birth_date: bool,
    pub expiry_date: bool,
    pub composite: bool,
}

#[uniffi::remote(Record)]
pub struct MrzResult {
    pub format: MrzFormat,
    pub document_code: String,
    pub issuing_country: String,
    pub surname: String,
    pub given_names: String,
    pub document_number: String,
    pub nationality: String,
    pub birth_date: Option<IsoDate>,
    pub sex: String,
    pub expiry_date: Option<IsoDate>,
    pub optional_data: String,
    pub checks: MrzChecks,
    pub valid: bool,
    pub raw: String,
}

#[uniffi::remote(Record)]
pub struct FieldSuggestion {
    pub key: String,
    pub value: String,
    pub verified: bool,
}

#[uniffi::remote(Record)]
pub struct TypeDetection {
    pub document_type: DocumentType,
    pub confident: bool,
}

#[uniffi::remote(Record)]
pub struct DateFieldHint {
    pub initial: IsoDate,
    pub earliest: Option<IsoDate>,
    pub latest: Option<IsoDate>,
}

#[uniffi::remote(Record)]
pub struct PersonDto {
    pub id: String,
    pub display_name: String,
    pub notes: Option<String>,
    pub aliases: Vec<String>,
}

#[uniffi::remote(Record)]
pub struct FieldDto {
    pub key: String,
    pub label: String,
    pub kind: FieldKind,
    pub sensitivity: Sensitivity,
    pub protected: bool,
    pub value: String,
}

#[uniffi::remote(Enum)]
pub enum AttachmentKind {
    Image,
    Pdf,
}

#[uniffi::remote(Record)]
pub struct AttachmentDto {
    pub id: String,
    pub kind: AttachmentKind,
    pub label: Option<String>,
}

#[uniffi::remote(Enum)]
pub enum VersionKind {
    Original,
    Attestation,
    Translation,
    CertifiedCopy,
    Other,
}

#[uniffi::remote(Record)]
pub struct VersionDto {
    pub id: String,
    pub kind: VersionKind,
    pub language: Option<String>,
    pub label: Option<String>,
    pub sort_index: u32,
    pub attachments: Vec<AttachmentDto>,
}

#[uniffi::remote(Record)]
pub struct Lifecycle {
    pub created_at: i64,
    pub updated_at: i64,
}

#[uniffi::remote(Record)]
pub struct DocumentDto {
    pub id: String,
    pub document_type: DocumentType,
    pub holder_id: String,
    pub title: String,
    pub issue_date: Option<IsoDate>,
    pub expiry_date: Option<IsoDate>,
    pub reminder_days: Option<u32>,
    pub notes: Option<String>,
    pub fields: Vec<FieldDto>,
    pub versions: Vec<VersionDto>,
    pub lifecycle: Lifecycle,
}

#[uniffi::remote(Record)]
pub struct WalletDto {
    pub schema_version: u32,
    pub people: Vec<PersonDto>,
    pub documents: Vec<DocumentDto>,
}

#[derive(Debug, uniffi::Error)]
pub enum CoreError {
    InvalidWallet { reason: String },
    UnsupportedSchemaVersion { version: u32 },
}

impl std::fmt::Display for CoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            CoreError::InvalidWallet { reason } => write!(f, "invalid wallet data: {reason}"),
            CoreError::UnsupportedSchemaVersion { version } => {
                write!(f, "unsupported schema version {version}")
            }
        }
    }
}

impl std::error::Error for CoreError {}

#[uniffi::export]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").into()
}

#[uniffi::export]
pub fn document_types() -> Vec<DocumentType> {
    DocumentType::ALL.to_vec()
}

/// The types most people add, for the top of the manual type list.
#[uniffi::export]
pub fn common_document_types() -> Vec<DocumentType> {
    DocumentType::COMMON.to_vec()
}

/// The most likely type of the document in OCR text, or `None`.
#[uniffi::export]
pub fn detect_document_type(ocr_text: String, today: IsoDate) -> Option<TypeDetection> {
    core::detect_document_type(&ocr_text, today)
}

/// Where a date picker opens for a field, and the days it allows.
#[uniffi::export]
pub fn date_field_hint(document_type: DocumentType, key: String, today: IsoDate) -> DateFieldHint {
    core::date_field_hint(document_type, &key, today)
}

#[uniffi::export]
pub fn document_template(document_type: DocumentType) -> DocumentTemplate {
    core::template(document_type)
}

#[uniffi::export]
pub fn suggested_reminder_days(document_type: DocumentType) -> Option<u32> {
    document_type.suggested_reminder_days()
}

#[uniffi::export]
pub fn normalize_field(kind: FieldKind, value: String) -> String {
    core::normalize(kind, &value)
}

#[uniffi::export]
pub fn validate_field(kind: FieldKind, value: String) -> Option<ValidationIssue> {
    core::validate(kind, &value)
}

#[uniffi::export]
pub fn format_field_for_display(kind: FieldKind, value: String) -> String {
    core::format_for_display(kind, &value)
}

#[uniffi::export]
pub fn is_forbidden_field_label(label: String) -> bool {
    core::is_forbidden_field_label(&label)
}

#[uniffi::export]
pub fn expiry_date_from_value(kind: FieldKind, value: String) -> Option<IsoDate> {
    core::expiry_date_from_value(kind, &value)
}

#[uniffi::export]
pub fn expiry_status(expiry: Option<IsoDate>, today: IsoDate, warning_days: u32) -> ExpiryStatus {
    core::expiry_status(expiry, today, warning_days)
}

#[uniffi::export]
pub fn reminder_date(expiry: IsoDate, days_before: u32, today: IsoDate) -> Option<IsoDate> {
    core::reminder_date(expiry, days_before, today)
}

#[uniffi::export]
pub fn trip_validity(
    document_type: DocumentType,
    expiry: Option<IsoDate>,
    trip_date: IsoDate,
) -> TripValidity {
    core::trip_validity(document_type, expiry, trip_date)
}

#[uniffi::export]
pub fn parse_mrz(text: String, today: IsoDate) -> Option<MrzResult> {
    core::parse_mrz(&text, today)
}

#[uniffi::export]
pub fn suggest_fields(document_type: DocumentType, ocr_text: String, today: IsoDate) -> Vec<FieldSuggestion> {
    core::suggest_fields(document_type, &ocr_text, today)
}

/// Version kinds in the order they are offered.
#[uniffi::export]
pub fn version_kinds() -> Vec<VersionKind> {
    VersionKind::ALL.to_vec()
}

/// The stable name a version kind is stored under.
#[uniffi::export]
pub fn version_kind_name(kind: VersionKind) -> String {
    kind.persistence_name().into()
}

#[uniffi::export]
pub fn version_kind_from_name(name: String) -> Option<VersionKind> {
    VersionKind::from_persistence_name(&name)
}

/// Whether pages added to a saved document's version of this kind may be read to fill empty fields.
#[uniffi::export]
pub fn version_kind_reads_for_suggestions(kind: VersionKind) -> bool {
    kind.reads_for_suggestions()
}

/// BCP 47 tags offered first when choosing a version's language.
#[uniffi::export]
pub fn document_languages() -> Vec<String> {
    core::DOCUMENT_LANGUAGES.iter().map(|s| s.to_string()).collect()
}

#[uniffi::export]
pub fn normalize_language_tag(tag: String) -> Option<String> {
    core::normalize_language_tag(&tag)
}

#[uniffi::export]
pub fn normalize_version_label(label: String) -> Option<String> {
    core::normalize_version_label(&label)
}

/// The one version that a document stored before versions existed gets (see `model::legacy_version`).
#[uniffi::export]
pub fn legacy_version(document_id: String, attachments: Vec<AttachmentDto>) -> VersionDto {
    core::model::legacy_version(&document_id, attachments)
}

/// The wallet schema version that `encode_wallet` writes.
#[uniffi::export]
pub fn wallet_schema_version() -> u32 {
    core::model::SCHEMA_VERSION
}

#[uniffi::export]
pub fn encode_wallet(mut wallet: WalletDto) -> Result<String, CoreError> {
    // DTOs are always in the current shape (older ones are upgraded when decoded), so say so.
    wallet.schema_version = core::model::SCHEMA_VERSION;
    serde_json::to_string(&wallet).map_err(|e| CoreError::InvalidWallet {
        reason: e.to_string(),
    })
}

#[uniffi::export]
pub fn decode_wallet(json: String) -> Result<WalletDto, CoreError> {
    let wallet: WalletDto = serde_json::from_str(&json).map_err(|e| CoreError::InvalidWallet {
        reason: e.to_string(),
    })?;
    if wallet.schema_version > core::model::SCHEMA_VERSION {
        return Err(CoreError::UnsupportedSchemaVersion {
            version: wallet.schema_version,
        });
    }
    Ok(wallet)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wallet_schema_guard() {
        let future = r#"{"schema_version":99,"people":[],"documents":[]}"#;
        assert!(matches!(
            decode_wallet(future.into()),
            Err(CoreError::UnsupportedSchemaVersion { version: 99 })
        ));
        let ok = decode_wallet(r#"{"schema_version":2,"people":[],"documents":[]}"#.into()).unwrap();
        assert_eq!(
            encode_wallet(ok).unwrap(),
            r#"{"schema_version":2,"people":[],"documents":[]}"#
        );
        assert!(decode_wallet(r#"{"schema_version":3,"people":[],"documents":[]}"#.into()).is_err());
    }

    #[test]
    fn previous_schema_still_decodes() {
        let v1 = r#"{"schema_version":1,"people":[],"documents":[{"id":"d","document_type":"visa",
            "holder_id":"p","title":"Visa","fields":[],"attachments":[{"id":"a","kind":"image"}],
            "lifecycle":{"created_at":0,"updated_at":0}}]}"#;
        let wallet = decode_wallet(v1.into()).unwrap();
        let versions = &wallet.documents[0].versions;
        assert_eq!(versions.len(), 1);
        assert_eq!(versions[0].kind, VersionKind::Original);
        assert_eq!(versions[0].id, "d");
        assert_eq!(versions[0].attachments[0].id, "a");
        assert!(encode_wallet(wallet)
            .unwrap()
            .contains(r#""versions":[{"id":"d","kind":"original""#));
    }

    #[test]
    fn version_kind_names_round_trip() {
        for kind in version_kinds() {
            assert_eq!(version_kind_from_name(version_kind_name(kind)), Some(kind));
        }
        assert_eq!(wallet_schema_version(), 2);
    }

    #[test]
    fn trip_validity_passes_through() {
        let d = |s: &str| Date::parse_iso(s).unwrap();
        assert_eq!(
            trip_validity(DocumentType::Passport, Some(d("2026-05-01")), d("2026-03-01")),
            TripValidity::ShortValidity { days_after_trip: 61 }
        );
        assert_eq!(
            trip_validity(DocumentType::Visa, None, d("2026-03-01")),
            TripValidity::NoExpiry
        );
    }
}
