//! Platform-independent document semantics for DocWallet.
//!
//! No I/O, no async, no platform code: templates, field sensitivity,
//! normalization/validation, ICAO MRZ parsing, expiry status, document versions and portable DTOs.

pub mod date;
pub mod detect;
pub mod expiry;
pub mod model;
pub mod mrz;
pub mod suggest;
pub mod template;
pub mod validate;
pub mod version;

pub use date::Date;
pub use detect::{date_field_hint, detect_document_type, DateFieldHint, TypeDetection};
pub use expiry::{
    expiry_status, reminder_date, trip_validity, ExpiryStatus, TripValidity, DEFAULT_WARNING_DAYS,
};
pub use mrz::{parse_mrz, MrzChecks, MrzFormat, MrzResult};
pub use suggest::{suggest_fields, FieldSuggestion};
pub use template::{
    template, DocumentCategory, DocumentTemplate, DocumentType, FieldDefinition, FieldKind, Sensitivity,
};
pub use validate::{
    cn_resident_id_valid, expiry_date_from_value, format_for_display, iban_valid, is_forbidden_field_label,
    luhn_valid, normalize, validate, ValidationIssue,
};
pub use version::{
    normalize_language_tag, normalize_version_label, VersionKind, DOCUMENT_LANGUAGES, MAX_VERSION_LABEL_CHARS,
};
