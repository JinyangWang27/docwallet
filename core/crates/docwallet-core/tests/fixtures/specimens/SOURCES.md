# Specimen OCR fixtures

Each `.txt` file is the text the app passes to `suggest_fields` for one specimen image: Apple Vision's Latin
pass, plus its Simplified Chinese pass when the Latin pass has no MRZ (see `OCRService.recognizeText` in
`apps/ios`). The text was recognized on macOS from the images below. The images aren't in the repo.

All are specimens with made-up data, except where noted. On `cn-visa` the holder's name was replaced with
`A. SPECIMEN`.

| File | Image (Wikimedia Commons) | Licence | Author |
|---|---|---|---|
| `eu-passport.txt` | [Dutch passport specimen issued 9 March 2014](https://commons.wikimedia.org/wiki/File:Dutch_passport_specimen_issued_9_March_2014.jpg) | CC0 | Rijksdienst voor Identiteitsgegevens (RvIG) |
| `eu-national_id.txt` | [Dutch identity card front specimen issued 9 March 2014](https://commons.wikimedia.org/wiki/File:Dutch_identity_card_front_specimen_issued_9_March_2014.jpg) | CC0 | RvIG |
| `eu-visa.txt` | [Czech visa specimen](https://commons.wikimedia.org/wiki/File:Czech_visa_specimen.jpg) (blank) | CC0 | Unknown |
| `eu-driving.txt` | [2013-2023 GRC Driving Licence Specimen FRONT](https://commons.wikimedia.org/wiki/File:2013-2023_GRC_Driving_Licence_Specimen_FRONT.jpg) | Public domain | Greek Government |
| `eu-insurance_de.txt` | [Elektronische Gesundheitskarte Mustermann RS](https://commons.wikimedia.org/wiki/File:Elektronische_Gesundheitskarte_Mustermann_RS.svg) (EHIC side) | Public domain | Lumu |
| `eu-insurance_fr.txt` | [Carte Européenne d'Assurance Maladie France](https://commons.wikimedia.org/wiki/File:Carte_Europ%C3%A9enne_d%27Assurance_Maladie_France.svg) | Public domain | Conseil Européen / Futurhit12 |
| `cn-passport.txt` | [Chinese passport (2012 version)](https://commons.wikimedia.org/wiki/File:Chinese_passport_(2012_version).jpg) | Public domain | National Immigration Administration, PRC |
| `cn-national_id.txt` | [PRC resident identity card (SAMPLE)](https://commons.wikimedia.org/wiki/File:The_People%27s_Republic_of_China_resident_identity_card_(SAMPLE).png) (placeholders) | Public domain | Discovery23 |
| `cn-residence.txt` | [Foreign Permanent Resident ID Card PRC 2023 Front](https://commons.wikimedia.org/wiki/File:Foreign_Permanent_Resident_ID_Card_PRC_2023_Front.jpg) (side without data) | Public domain | National Immigration Administration, PRC |
| `cn-visa.txt` | [ChineseVisaForUSTourist](https://commons.wikimedia.org/wiki/File:ChineseVisaForUSTourist.jpg) (real visa, birth date and passport number masked by the uploader; name replaced) | Public domain | Sbharris |
| `cn-driving.txt` | [Driving License of the P.R.China Simple sample (2013)](https://commons.wikimedia.org/wiki/File:Driving_License_of_the_P.R.China_Simple_sample(Reserved_copy,2013_edition).png) (placeholders) | Public domain | PRC |
| `cn-bank.txt` | [银联BC双标卡](https://commons.wikimedia.org/wiki/File:%E9%93%B6%E8%81%94BC%E5%8F%8C%E6%A0%87%E5%8D%A1.jpg) | CC BY-SA 4.0 | Lhzss8 |
| `cn-insurance.txt` | [Social Security Card of People's Republic of China](https://commons.wikimedia.org/wiki/File:Social_Security_Card_of_People%27s_Republic_of_China.png) (blank) | Public domain | Ministry of Human Resources and Social Security, PRC |
| `cn-birth.txt` | [Chinese Medical Certificate of Birth](https://commons.wikimedia.org/wiki/File:Chinese_Medical_Certificate_of_Birth.jpg) (blank) | Public domain | National Health and Family Planning Commission, PRC |
| `ae-passport.txt` | [Emirati Passport Bio data page](https://commons.wikimedia.org/wiki/File:Emirati_Passport_Bio_data_page.png) (real, personal data blacked out by the uploader) | CC BY-SA 4.0 | SpiresTech04 |
| `ae-national_id.txt` | [Emirates ID Card For UAE Citizens (New)](https://commons.wikimedia.org/wiki/File:Emirates_ID_Card_For_UAE_Citizens_(New).png) | CC BY-SA 4.0 | TMHAKIM |
| `ae-driving.txt` | Abu Dhabi driving licence specimen, front: image 127805 from the EU Council's [PRADO](https://www.consilium.europa.eu/prado/) register, saved by hand (PRADO blocks automated downloads) | © European Union, PRADO | EU Council |

The CC BY-SA 4.0 fixtures are derived from those images under the same licence.

No free specimen was found for: EU residence permit, bank card, birth and marriage certificates; Chinese
marriage certificate; UAE residence permit, visa, bank card, insurance card, birth and
marriage certificates.

Degrees, police clearance certificates and professional licences have no specimens here: issuers don't
publish blank ones under a free licence. Their detection and suggestions are tested with synthetic text in
`detect.rs` and `suggest.rs`.
