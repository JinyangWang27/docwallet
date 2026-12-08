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
    /// A degree or diploma. A transcript is kept with its degree, not as a type of its own.
    Degree,
    /// A police clearance (good conduct) certificate.
    PoliceClearance,
    /// A licence to practise a profession (medicine, nursing, engineering, law…).
    ProfessionalLicence,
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
    /// Degrees and professional licences.
    Education,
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
    /// Shown up front when adding a document; the rest sit under "More details" until they hold a value.
    /// Defaults to false so templates serialized before this field existed still read.
    #[serde(default)]
    pub primary: bool,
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
    /// Keys of the public fields whose values tell two documents of this type apart on their wallet card
    /// ("Bachelor of Engineering · University of Example"), in order. Empty when the holder and the expiry
    /// already do.
    #[serde(default)]
    pub card_keys: Vec<String>,
}

impl DocumentType {
    pub const ALL: [DocumentType; 13] = [
        DocumentType::Passport,
        DocumentType::NationalId,
        DocumentType::ResidencePermit,
        DocumentType::Visa,
        DocumentType::DrivingLicence,
        DocumentType::BankCard,
        DocumentType::InsuranceCard,
        DocumentType::BirthCertificate,
        DocumentType::MarriageCertificate,
        DocumentType::Degree,
        DocumentType::PoliceClearance,
        DocumentType::ProfessionalLicence,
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
            // A clearance is a certificate about the holder issued by a civil authority, kept and handed over
            // like the other certificates; it proves no identity.
            BirthCertificate | MarriageCertificate | PoliceClearance => DocumentCategory::Civil,
            // A licence to practise rests on a qualification and belongs with it.
            Degree | ProfessionalLicence => DocumentCategory::Education,
            Other => DocumentCategory::Other,
        }
    }

    /// Suggested days before expiry for the reminder, or `None` for types that don't expire.
    /// Documents that take long to renew (passports, permits) get more notice.
    pub fn suggested_reminder_days(self) -> Option<u32> {
        use DocumentType::*;
        match self {
            Passport => Some(180),
            // Renewing a licence to practise needs proof of continuing education, fees and the board's
            // processing, and practising on a lapsed one is not allowed.
            NationalId | ResidencePermit | Visa | ProfessionalLicence => Some(90),
            DrivingLicence => Some(60),
            // A clearance is usually accepted for 3 to 6 months after issue, and a new one takes days to a
            // few weeks: a month's notice is enough to order one, and a longer lead would fire on the day a
            // short-lived certificate is added.
            BankCard | InsuranceCard | PoliceClearance | Other => Some(30),
            BirthCertificate | MarriageCertificate | Degree => None,
        }
    }

    /// Keys of the fields shown on the document's card below its title. Only public fields: the card is shown
    /// in lists, search results and the app switcher's snapshot.
    fn card_keys(self) -> &'static [&'static str] {
        use DocumentType::*;
        match self {
            // Two degrees from one school may differ only by their subject.
            Degree => &["qualification", "field_of_study", "institution"],
            ProfessionalLicence => &["profession", "issuing_authority"],
            PoliceClearance => &["issuing_country"],
            Visa => &["visa_type", "issuing_country"],
            BankCard => &["bank_name"],
            InsuranceCard => &["insurer"],
            Passport | NationalId | ResidencePermit | DrivingLicence | BirthCertificate
            | MarriageCertificate | Other => &[],
        }
    }

    /// Keys of the fields shown up front when adding a document of this type.
    fn primary_keys(self) -> &'static [&'static str] {
        use DocumentType::*;
        match self {
            Passport | NationalId | ResidencePermit | DrivingLicence => {
                &["surname", "given_names", "document_number", "expiry_date"]
            }
            Visa => &["visa_type", "issuing_country", "document_number", "expiry_date"],
            BankCard => &["bank_name", "card_number", "card_expiry"],
            InsuranceCard => &["insurer", "member_number", "expiry_date"],
            BirthCertificate => &["full_name", "date_of_birth", "certificate_number"],
            MarriageCertificate => &["spouse_1", "spouse_2", "marriage_date"],
            Degree => &["qualification", "institution", "issue_date", "certificate_number"],
            PoliceClearance => &[
                "issuing_country",
                "certificate_number",
                "issue_date",
                "expiry_date",
            ],
            ProfessionalLicence => &[
                "profession",
                "document_number",
                "issuing_authority",
                "expiry_date",
            ],
            Other => &["document_number", "issue_date", "expiry_date"],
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
            Degree => "Degree / Diploma",
            PoliceClearance => "Police Clearance Certificate",
            ProfessionalLicence => "Professional Licence",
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
        primary: false,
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

    let (mut fields, issue_key, expiry_key) = match document_type {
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
                f("place_of_issue", "Place of issue", K::Text, PUB),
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
        // Degree certificates and licence numbers are shown to employers and listed in public registers, so
        // they are not protected by default (the user can still protect them).
        Degree => (
            vec![
                f("qualification", "Qualification", K::Text, PUB),
                f("field_of_study", "Field of study", K::Text, PUB),
                f("institution", "Institution", K::Text, PUB),
                f("issuing_country", "Country", K::Country, PUB),
                f("issue_date", "Date awarded", K::Date, PUB),
                f("certificate_number", "Certificate number", K::DocumentNumber, PUB),
            ],
            Some("issue_date"),
            None,
        ),
        // The certificate number lets anyone holding it look up the holder's record check with the issuer.
        PoliceClearance => (
            vec![
                authority(),
                f("issuing_country", "Country", K::Country, PUB),
                f("certificate_number", "Certificate number", K::DocumentNumber, SEN),
                issue(),
                f("expiry_date", "Valid until", K::Date, PUB),
                f("purpose", "Purpose", K::Text, PUB),
            ],
            Some("issue_date"),
            Some("expiry_date"),
        ),
        ProfessionalLicence => (
            vec![
                f("profession", "Profession / licence", K::Text, PUB),
                authority(),
                f(
                    "document_number",
                    "Registration / licence number",
                    K::DocumentNumber,
                    PUB,
                ),
                f("issuing_country", "Country", K::Country, PUB),
                issue(),
                expiry(),
            ],
            Some("issue_date"),
            Some("expiry_date"),
        ),
        Other => (
            vec![number("Document number"), issue(), expiry()],
            Some("issue_date"),
            Some("expiry_date"),
        ),
    };

    let primary = document_type.primary_keys();
    for field in &mut fields {
        field.primary = primary.contains(&field.key.as_str());
    }

    DocumentTemplate {
        document_type,
        category: document_type.category(),
        name: document_type.name().into(),
        fields,
        issue_date_key: issue_key.map(Into::into),
        expiry_date_key: expiry_key.map(Into::into),
        card_keys: document_type.card_keys().iter().map(|k| k.to_string()).collect(),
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
    fn primary_fields_exist_in_every_template() {
        for t in DocumentType::ALL {
            let tpl = template(t);
            let primary = tpl.fields.iter().filter(|f| f.primary).count();
            assert_eq!(
                primary,
                t.primary_keys().len(),
                "{t:?} lists a primary key it doesn't have"
            );
            assert!(primary > 0, "{t:?} has no primary field");
        }
        let p = template(DocumentType::Passport);
        assert!(!p.fields.iter().find(|f| f.key == "mrz").unwrap().primary);
    }

    #[test]
    fn reminder_suggestions_follow_expiry() {
        for t in DocumentType::ALL {
            assert_eq!(
                t.suggested_reminder_days().is_some(),
                template(t).expiry_date_key.is_some(),
                "{t:?}"
            );
        }
        assert_eq!(DocumentType::Passport.suggested_reminder_days(), Some(180));
    }

    #[test]
    fn field_definition_without_primary_still_reads() {
        let json = r#"{"key":"surname","label":"Surname","kind":"name","sensitivity":"public"}"#;
        let field: FieldDefinition = serde_json::from_str(json).unwrap();
        assert!(!field.primary);
    }

    #[test]
    fn categories() {
        assert_eq!(DocumentType::Passport.category(), DocumentCategory::Identity);
        assert_eq!(DocumentType::Visa.category(), DocumentCategory::Travel);
        assert_eq!(DocumentType::BankCard.category(), DocumentCategory::Finance);
        assert_eq!(DocumentType::Degree.category(), DocumentCategory::Education);
        assert_eq!(
            DocumentType::ProfessionalLicence.category(),
            DocumentCategory::Education
        );
        assert_eq!(DocumentType::PoliceClearance.category(), DocumentCategory::Civil);
    }

    #[test]
    fn card_keys_are_public_fields_of_the_template() {
        for t in DocumentType::ALL {
            let tpl = template(t);
            for key in &tpl.card_keys {
                let field = tpl.fields.iter().find(|f| &f.key == key);
                assert_eq!(
                    field.map(|f| f.sensitivity),
                    Some(Sensitivity::Public),
                    "{t:?} {key}"
                );
            }
        }
        assert_eq!(
            template(DocumentType::Degree).card_keys,
            ["qualification", "field_of_study", "institution"]
        );
        // A template serialized before card keys existed still loads, without them.
        let mut old = serde_json::to_value(template(DocumentType::Degree)).unwrap();
        old.as_object_mut().unwrap().remove("card_keys");
        let loaded: DocumentTemplate = serde_json::from_value(old).unwrap();
        assert!(loaded.card_keys.is_empty());
        assert!(template(DocumentType::Passport).card_keys.is_empty());
    }

    #[test]
    fn education_and_clearance_templates() {
        let get = |t: DocumentType, k: &str| {
            template(t)
                .fields
                .into_iter()
                .find(|f| f.key == k)
                .unwrap_or_else(|| panic!("{t:?} has no {k}"))
        };
        let degree = template(DocumentType::Degree);
        assert_eq!(degree.expiry_date_key, None);
        assert_eq!(DocumentType::Degree.suggested_reminder_days(), None);
        assert_eq!(get(DocumentType::Degree, "issue_date").label, "Date awarded");
        let number = get(DocumentType::Degree, "certificate_number");
        assert!(!number.sensitivity.protected_by_default());
        assert!(!get(DocumentType::Degree, "field_of_study").primary);

        assert_eq!(DocumentType::PoliceClearance.suggested_reminder_days(), Some(30));
        assert_eq!(
            get(DocumentType::PoliceClearance, "expiry_date").label,
            "Valid until"
        );
        let reference = get(DocumentType::PoliceClearance, "certificate_number");
        assert!(reference.sensitivity.protected_by_default() && !reference.sensitivity.protection_required());

        assert_eq!(
            DocumentType::ProfessionalLicence.suggested_reminder_days(),
            Some(90)
        );
        let licence = get(DocumentType::ProfessionalLicence, "document_number");
        assert_eq!(licence.label, "Registration / licence number");
        assert!(!licence.sensitivity.protected_by_default());
    }

    #[test]
    fn new_types_round_trip_in_snake_case() {
        for (t, name) in [
            (DocumentType::Degree, "\"degree\""),
            (DocumentType::PoliceClearance, "\"police_clearance\""),
            (DocumentType::ProfessionalLicence, "\"professional_licence\""),
        ] {
            assert_eq!(serde_json::to_string(&t).unwrap(), name);
            assert_eq!(serde_json::from_str::<DocumentType>(name).unwrap(), t);
        }
        let education = serde_json::to_string(&DocumentCategory::Education).unwrap();
        assert_eq!(education, "\"education\"");
    }
}
