//! Document types, field kinds, sensitivity and the standard templates.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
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
    Other,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DocumentCategory {
    Identity,
    Travel,
    Driving,
    Finance,
    Insurance,
    Civil,
    Other,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FieldKind {
    Text,
    Name,
    Date,
    /// Card style `MM/YY` expiry.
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Sensitivity {
    Public,
    Sensitive,
    HighlySensitive,
}

impl Sensitivity {
    /// Default protection policy: anything non-public is masked and needs authentication.
    pub fn protected_by_default(self) -> bool {
        self != Sensitivity::Public
    }

    /// Highly sensitive values may never be stored unprotected.
    pub fn protection_required(self) -> bool {
        self == Sensitivity::HighlySensitive
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FieldDefinition {
    pub key: String,
    /// English label; clients localize by key.
    pub label: String,
    pub kind: FieldKind,
    pub sensitivity: Sensitivity,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DocumentTemplate {
    pub document_type: DocumentType,
    pub category: DocumentCategory,
    pub name: String,
    pub fields: Vec<FieldDefinition>,
    /// Key of the field that carries the issue date, if any.
    pub issue_date_key: Option<String>,
    /// Key of the field that carries the expiry date, if any.
    pub expiry_date_key: Option<String>,
}

impl DocumentType {
    pub const ALL: [DocumentType; 10] = [
        DocumentType::Passport,
        DocumentType::NationalId,
        DocumentType::ResidencePermit,
        DocumentType::Visa,
        DocumentType::DrivingLicence,
        DocumentType::BankCard,
        DocumentType::InsuranceCard,
        DocumentType::BirthCertificate,
        DocumentType::MarriageCertificate,
        DocumentType::Other,
    ];

    pub fn category(self) -> DocumentCategory {
        use DocumentType::*;
        match self {
            Passport | NationalId => DocumentCategory::Identity,
            ResidencePermit | Visa => DocumentCategory::Travel,
            DrivingLicence => DocumentCategory::Driving,
            BankCard => DocumentCategory::Finance,
            InsuranceCard => DocumentCategory::Insurance,
            BirthCertificate | MarriageCertificate => DocumentCategory::Civil,
            Other => DocumentCategory::Other,
        }
    }

    pub fn name(self) -> &'static str {
        use DocumentType::*;
        match self {
            Passport => "Passport",
            NationalId => "National ID Card",
            ResidencePermit => "Residence Permit",
            Visa => "Visa",
            DrivingLicence => "Driving Licence",
            BankCard => "Bank Card",
            InsuranceCard => "Insurance Card",
            BirthCertificate => "Birth Certificate",
            MarriageCertificate => "Marriage Certificate",
            Other => "Other Document",
        }
    }
}

const PUB: Sensitivity = Sensitivity::Public;
const SEN: Sensitivity = Sensitivity::Sensitive;
const HI: Sensitivity = Sensitivity::HighlySensitive;

fn f(key: &str, label: &str, kind: FieldKind, sensitivity: Sensitivity) -> FieldDefinition {
    FieldDefinition {
        key: key.into(),
        label: label.into(),
        kind,
        sensitivity,
    }
}

/// The standard template for a document type. Templates are suggestions:
/// documents may leave fields empty and add custom fields.
pub fn template(document_type: DocumentType) -> DocumentTemplate {
    use DocumentType::*;
    use FieldKind as K;
    let surname = || f("surname", "Surname", K::Name, PUB);
    let given = || f("given_names", "Given names", K::Name, PUB);
    let number = |label: &str| f("document_number", label, K::DocumentNumber, HI);
    let nationality = || f("nationality", "Nationality", K::Country, PUB);
    let country = || f("issuing_country", "Issuing country", K::Country, PUB);
    let dob = || f("date_of_birth", "Date of birth", K::Date, SEN);
    let pob = || f("place_of_birth", "Place of birth", K::Text, SEN);
    let sex = || f("sex", "Sex", K::Sex, PUB);
    let issue = || f("issue_date", "Date of issue", K::Date, PUB);
    let expiry = || f("expiry_date", "Date of expiry", K::Date, PUB);
    let authority = || f("issuing_authority", "Issuing authority", K::Text, PUB);
    let address = || f("address", "Address", K::Address, SEN);
    let mrz = || f("mrz", "Machine-readable zone", K::Mrz, HI);

    let (fields, issue_key, expiry_key) = match document_type {
        Passport => (
            vec![
                surname(),
                given(),
                number("Passport number"),
                nationality(),
                country(),
                dob(),
                pob(),
                sex(),
                issue(),
                expiry(),
                authority(),
                f("personal_number", "Personal number", K::DocumentNumber, HI),
                mrz(),
            ],
            Some("issue_date"),
            Some("expiry_date"),
        ),
        NationalId => (
            vec![
                surname(),
                given(),
                number("ID number"),
                f("personal_number", "Personal number", K::DocumentNumber, HI),
                nationality(),
                dob(),
                sex(),
                address(),
                issue(),
                expiry(),
                authority(),
                mrz(),
            ],
            Some("issue_date"),
            Some("expiry_date"),
        ),
        ResidencePermit => (
            vec![
                surname(),
                given(),
                number("Permit number"),
                f("permit_type", "Permit type", K::Text, PUB),
                nationality(),
                country(),
                dob(),
                issue(),
                expiry(),
                f("remarks", "Remarks", K::Text, PUB),
                mrz(),
            ],
            Some("issue_date"),
            Some("expiry_date"),
        ),
        Visa => (
            vec![
                surname(),
                given(),
                number("Visa number"),
                f("visa_type", "Visa type", K::Text, PUB),
                country(),
                f("entries", "Number of entries", K::Text, PUB),
                f("passport_number", "Passport number", K::DocumentNumber, HI),
                f("issue_date", "Valid from", K::Date, PUB),
                f("expiry_date", "Valid until", K::Date, PUB),
                mrz(),
            ],
            Some("issue_date"),
            Some("expiry_date"),
        ),
        DrivingLicence => (
            vec![
                surname(),
                given(),
                number("Licence number"),
                f("licence_categories", "Categories", K::Text, PUB),
                dob(),
                address(),
                country(),
                issue(),
                expiry(),
                authority(),
            ],
            Some("issue_date"),
            Some("expiry_date"),
        ),
        BankCard => (
            vec![
                f("bank_name", "Bank", K::Text, PUB),
                f("cardholder_name", "Cardholder name", K::Name, PUB),
                f("card_number", "Card number", K::CardNumber, HI),
                f("card_expiry", "Expiry (MM/YY)", K::MonthYear, PUB),
                f("card_network", "Network", K::Text, PUB),
                f("iban", "IBAN", K::Iban, SEN),
                f("bic", "BIC / SWIFT", K::Bic, PUB),
            ],
            None,
            Some("card_expiry"),
        ),
        InsuranceCard => (
            vec![
                f("insurer", "Insurer", K::Text, PUB),
                f("insured_name", "Insured person", K::Name, PUB),
                f("member_number", "Member number", K::DocumentNumber, HI),
                f("policy_number", "Policy number", K::DocumentNumber, HI),
                dob(),
                f("phone", "Insurer phone", K::Phone, PUB),
                expiry(),
            ],
            None,
            Some("expiry_date"),
        ),
        BirthCertificate => (
            vec![
                f("full_name", "Full name", K::Name, PUB),
                dob(),
                pob(),
                f("certificate_number", "Certificate number", K::DocumentNumber, HI),
                f("father_name", "Father's name", K::Name, SEN),
                f("mother_name", "Mother's name", K::Name, SEN),
                f("registration_office", "Registration office", K::Text, PUB),
                issue(),
            ],
            Some("issue_date"),
            None,
        ),
        MarriageCertificate => (
            vec![
                f("spouse_1", "Spouse", K::Name, PUB),
                f("spouse_2", "Spouse", K::Name, PUB),
                f("marriage_date", "Date of marriage", K::Date, PUB),
                f("place_of_marriage", "Place of marriage", K::Text, PUB),
                f("certificate_number", "Certificate number", K::DocumentNumber, HI),
                f("registration_office", "Registration office", K::Text, PUB),
                issue(),
            ],
            Some("issue_date"),
            None,
        ),
        Other => (
            vec![number("Document number"), issue(), expiry()],
            Some("issue_date"),
            Some("expiry_date"),
        ),
    };

    DocumentTemplate {
        document_type,
        category: document_type.category(),
        name: document_type.name().into(),
        fields,
        issue_date_key: issue_key.map(Into::into),
        expiry_date_key: expiry_key.map(Into::into),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;

    #[test]
    fn every_template_is_consistent() {
        for t in DocumentType::ALL {
            let tpl = template(t);
            let keys: HashSet<_> = tpl.fields.iter().map(|f| f.key.as_str()).collect();
            assert_eq!(keys.len(), tpl.fields.len(), "duplicate key in {t:?}");
            for key in [&tpl.issue_date_key, &tpl.expiry_date_key].into_iter().flatten() {
                assert!(keys.contains(key.as_str()), "{t:?} references missing {key}");
            }
            assert!(!keys.iter().any(|k| k.contains("cvv") || k.contains("cvc")));
        }
    }

    #[test]
    fn identifying_numbers_are_highly_sensitive() {
        let p = template(DocumentType::Passport);
        let get = |k: &str| p.fields.iter().find(|f| f.key == k).unwrap().sensitivity;
        assert_eq!(get("document_number"), Sensitivity::HighlySensitive);
        assert_eq!(get("mrz"), Sensitivity::HighlySensitive);
        assert_eq!(get("date_of_birth"), Sensitivity::Sensitive);
        assert_eq!(get("issuing_country"), Sensitivity::Public);
        let card = template(DocumentType::BankCard);
        let card_number = card.fields.iter().find(|f| f.key == "card_number").unwrap();
        assert!(card_number.sensitivity.protection_required());
    }

    #[test]
    fn categories() {
        assert_eq!(DocumentType::Passport.category(), DocumentCategory::Identity);
        assert_eq!(DocumentType::Visa.category(), DocumentCategory::Travel);
        assert_eq!(DocumentType::BankCard.category(), DocumentCategory::Finance);
    }
}
