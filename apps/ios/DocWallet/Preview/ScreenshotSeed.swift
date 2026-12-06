#if DEBUG
    import DocWalletCore
    import Foundation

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
                _ values: [String: String]
            ) throws {
                let draft = DocumentDraft(type: type, holderID: holder.id, defaultReminderDays: nil)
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
            // A backup "just made", so the first-run backup prompt doesn't fill the wallet screenshot.
            UserDefaults.standard.set(Date.now.addingTimeInterval(60).timeIntervalSince1970, forKey: AppSettings.lastBackupKey)
        }
    }
#endif
