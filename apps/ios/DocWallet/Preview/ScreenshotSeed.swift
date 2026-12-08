#if DEBUG
    import DocWalletCore
    import Foundation
    import UIKit

    /// Fills an empty, isolated UI-test store with made-up documents for App Store screenshots.
    /// Only runs in DEBUG builds with `-seedScreenshotData` and `DOCWALLET_DATA_SUFFIX` set (see `AppBootstrap`).
    /// Every name and number here is fictitious.
    @MainActor
    enum ScreenshotSeed {
        static func run(_ store: WalletStore) throws {
            let zh = Locale.preferredLanguages.first?.hasPrefix("zh") == true
            let day = { (days: Double) in ISODay.string(from: .now.addingTimeInterval(days * 86_400)) }

            let emma = try store.createHolder(name: zh ? "林晓" : "Emma Carter")
            let leo = try store.createHolder(name: zh ? "林小雨" : "Leo Carter")
            let surname = zh ? "LIN" : "CARTER"
            let country = zh ? "CHN" : "GBR"

            func add(
                _ type: DocumentType, _ holder: Holder, title: String? = nil, scan: Bool = false,
                reminder: Bool = false, _ values: [String: String]
            ) throws {
                let draft = DocumentDraft(
                    type: type, holderID: holder.id,
                    defaultReminderDays: reminder ? AppSettings.suggestedReminderDays(for: type) : nil)
                if let title { draft.title = title }
                draft.fill(values)
                if scan, let page = ImportLoader.samplePage(), let jpeg = ImageProcessing.jpeg(page) {
                    draft.attachments.append(
                        DraftAttachment(kind: .image, label: String(localized: "Front"), pageCount: 1, newData: jpeg))
                }
                _ = try store.save(draft)
            }

            try add(.passport, emma, scan: true, [
                "surname": surname, "given_names": zh ? "XIAO" : "EMMA", "document_number": "X4820157",
                "nationality": country, "issuing_country": country, "date_of_birth": "1988-04-12",
                "issue_date": "2022-06-03", "expiry_date": day(4 * 365),
            ])
            try add(.passport, leo, [
                "surname": surname, "given_names": zh ? "XIAOYU" : "LEO", "document_number": "X7731906",
                "nationality": country, "issuing_country": country, "date_of_birth": "2016-09-21",
                "issue_date": "2021-12-01", "expiry_date": day(24),
            ])
            try add(.drivingLicence, emma, [
                "surname": surname, "given_names": zh ? "XIAO" : "EMMA", "document_number": "CARTE804128E99XY",
                "issuing_country": country, "licence_categories": "B, AM", "issue_date": "2019-03-14",
                "expiry_date": day(6 * 365),
            ])
            try add(.bankCard, emma, title: zh ? "日常储蓄卡" : "Everyday debit card", [
                "bank_name": zh ? "示例银行" : "Example Bank", "cardholder_name": zh ? "LIN XIAO" : "EMMA CARTER",
                "card_number": "4111111111111111", "card_expiry": "08/29", "card_network": "Visa",
            ])
            try add(.insuranceCard, emma, title: zh ? "家庭医疗保险" : "Family health cover", [
                "insurer": zh ? "示例保险" : "Example Health", "insured_name": zh ? "林晓" : "Emma Carter",
                "member_number": "EH-2048-7731", "expiry_date": day(300),
            ])
            try add(.birthCertificate, leo, [
                "full_name": zh ? "林小雨" : "Leo Carter", "date_of_birth": "2016-09-21",
                "certificate_number": "BC-2016-004417",
            ])
            if ProcessInfo.processInfo.arguments.contains("-seedVersions") {
                try addMarriageCertificate(store, holder: emma, zh: zh)
            }
            if ProcessInfo.processInfo.arguments.contains("-seedNewTypes") { try addNewTypes() }

            /// Two degrees, a police clearance and a professional licence, for screenshots of those types only (the
            /// App Store set leaves them out).
            func addNewTypes() throws {
                try add(.degree, emma, [
                    "qualification": zh ? "工学学士" : "Bachelor of Engineering",
                    "field_of_study": zh ? "计算机科学与技术" : "Computer Science",
                    "institution": zh ? "示例大学" : "University of Example", "issuing_country": country,
                    "issue_date": "2010-06-30", "certificate_number": "UOE-2010-04512",
                ])
                // A second degree, so the cards show what tells them apart.
                try add(.degree, emma, [
                    "qualification": zh ? "工商管理硕士" : "Master of Business Administration",
                    "institution": zh ? "示例商学院" : "Example Business School", "issuing_country": country,
                    "issue_date": "2015-07-15", "certificate_number": "EBS-2015-00871",
                ])
                try add(.policeClearance, emma, reminder: true, [
                    "issuing_authority": zh ? "示例市公安局" : "Example Police Records Office", "issuing_country": country,
                    "certificate_number": "PCC-2026-778812", "issue_date": day(-80), "expiry_date": day(10),
                    "purpose": zh ? "签证申请" : "Visa application",
                ])
                try add(.professionalLicence, emma, reminder: true, [
                    "profession": zh ? "执业医师" : "Medical Practitioner",
                    "issuing_authority": zh ? "示例市卫生健康委员会" : "Example Medical Council",
                    "document_number": "MC-7712345", "issuing_country": country, "issue_date": "2021-01-01",
                    "expiry_date": day(400),
                ])
            }

            // A backup "just made", so the first-run backup prompt doesn't fill the wallet screenshot.
            UserDefaults.standard.set(Date.now.addingTimeInterval(60).timeIntervalSince1970, forKey: AppSettings.lastBackupKey)
        }

        /// A made-up marriage certificate in three versions (with `-seedVersions`): the original in Chinese, an
        /// attestation sticker, and an Arabic translation, each on drawn specimen pages.
        static func addMarriageCertificate(_ store: WalletStore, holder: Holder, zh: Bool) throws {
            let draft = DocumentDraft(type: .marriageCertificate, holderID: holder.id, defaultReminderDays: nil)
            draft.fill([
                "spouse_1": zh ? "林晓" : "Emma Carter", "spouse_2": zh ? "王明" : "Daniel Wang",
                "marriage_date": "2019-05-20", "place_of_marriage": zh ? "上海" : "Shanghai",
                "certificate_number": "J310000-2019-004417",
            ])
            draft.versions[0].language = "zh"
            let original = [
                page(["结婚证", "持证人 林晓", "登记日期 2019年05月20日", "结婚证字号 J310000-2019-004417"], ink: .systemRed),
                page(["结婚证", "男方 王明", "女方 林晓", "婚姻登记机关 上海"], ink: .systemRed),
            ]
            draft.addPages(original.compactMap { $0 }.map { DraftAttachment(kind: .image, label: "", pageCount: 1, newData: $0) },
                           to: draft.versions[0].id)
            let document = try store.save(draft)
            let sticker = page(["ATTESTATION", "Ministry of Foreign Affairs", "No. 0000-SPECIMEN", "Seal · Signature"], ink: .systemGreen)
            try store.addVersion(
                to: document, kind: .attestation, language: nil, label: "MOFA",
                pages: [sticker].compactMap { $0 }.map { DraftAttachment(kind: .image, label: "Sticker", pageCount: 1, newData: $0) })
            let translation = [
                page(["ترجمة قانونية", "عقد زواج", "صفحة ١"], ink: .systemBlue, rightToLeft: true),
                page(["ترجمة قانونية", "الزوج: وانغ مينغ", "صفحة ٢"], ink: .systemBlue, rightToLeft: true),
                page(["ترجمة قانونية", "الزوجة: لين شياو", "صفحة ٣"], ink: .systemBlue, rightToLeft: true),
            ]
            try store.addVersion(
                to: document, kind: .translation, language: "ar", label: "",
                pages: translation.compactMap { $0 }.enumerated().map {
                    DraftAttachment(kind: .image, label: String(localized: "Page \($0.offset + 1)"), pageCount: 1, newData: $0.element)
                })
        }

        /// A drawn page marked as a specimen: a title, a few lines, and a border in the given ink.
        private static func page(_ lines: [String], ink: UIColor, rightToLeft: Bool = false) -> Data? {
            let size = CGSize(width: 1000, height: 1400)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                UIColor(white: 0.98, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                ink.setStroke()
                let border = UIBezierPath(rect: CGRect(x: 40, y: 40, width: size.width - 80, height: size.height - 80))
                border.lineWidth = 8
                border.stroke()
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = rightToLeft ? .right : .left
                for (i, line) in lines.enumerated() {
                    let font = UIFont.systemFont(ofSize: i == 0 ? 72 : 40, weight: i == 0 ? .bold : .regular)
                    (line as NSString).draw(
                        in: CGRect(x: 100, y: 120 + CGFloat(i) * 110 + (i > 0 ? 60 : 0), width: size.width - 200, height: 100),
                        withAttributes: [.font: font, .foregroundColor: i == 0 ? ink : UIColor.darkGray, .paragraphStyle: paragraph])
                }
                ("SPECIMEN" as NSString).draw(
                    at: CGPoint(x: 260, y: size.height - 260),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 90, weight: .heavy), .foregroundColor: ink.withAlphaComponent(0.25)])
            }
            return ImageProcessing.normalizedJPEG(image)
        }
    }
#endif
