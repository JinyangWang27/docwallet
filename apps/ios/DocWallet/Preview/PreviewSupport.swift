#if DEBUG
    import DocWalletCore
    import SwiftData
    import SwiftUI

    /// Key store kept in memory. Used by SwiftUI previews and unit tests only.
    final class InMemoryKeyStore: KeyStoring {
        var data: Data?
        func load() throws -> Data? { data }
        func save(_ data: Data) throws { self.data = data }
        func delete() throws { data = nil }
    }

    /// Previews never release protected values.
    struct PreviewAuthenticator: Authenticating {
        func authenticate(reason: String, method: AuthMethod) async throws { throw AuthError.biometryUnavailable }
    }

    /// Synthetic, non-sensitive sample data for SwiftUI previews. Never used by the production store.
    @MainActor
    enum PreviewSupport {
        static func make(populated: Bool = true) -> (ModelContainer, WalletStore) {
            let schema = Schema(versionedSchema: DocWalletSchema.self)
            let container = try! ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let tmp = FileManager.default.temporaryDirectory.appending(path: "preview-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            let store = WalletStore(
                context: container.mainContext,
                vault: Vault(keyStore: InMemoryKeyStore(), markerURL: tmp.appending(path: "marker")),
                attachmentsDirectory: tmp, authenticator: PreviewAuthenticator(), privacy: PrivacySession(),
                reminders: nil)
            guard populated else { return (container, store) }

            let sam = try! store.createHolder(name: "Sam Sample")
            try! store.createHolder(name: "Alex Example")
            let passport = DocumentDraft(type: .passport, holderID: sam.id, defaultReminderDays: 30)
            passport.fill([
                "surname": "SAMPLE", "given_names": "SAM", "document_number": "X0000000", "nationality": "UTO",
                "issuing_country": "UTO", "date_of_birth": "1990-01-01", "issue_date": "2021-03-01",
                "expiry_date": ISODay.string(from: .now.addingTimeInterval(20 * 86_400)),
            ])
            try! store.save(passport)
            let card = DocumentDraft(type: .bankCard, holderID: sam.id, defaultReminderDays: 30)
            card.title = "Everyday card"
            card.fill(["bank_name": "Example Bank", "card_number": "4111111111111111", "card_expiry": "08/29"])
            try! store.save(card)
            let birth = DocumentDraft(type: .birthCertificate, holderID: sam.id, defaultReminderDays: nil)
            birth.fill(["full_name": "Sam Sample", "date_of_birth": "1990-01-01"])
            try! store.save(birth)
            return (container, store)
        }
    }

    extension DocumentDraft {
        func fill(_ values: [String: String]) {
            for (key, value) in values {
                if let i = fields.firstIndex(where: { $0.key == key }) { fields[i].value = value }
            }
        }
    }

    struct PreviewHost<Content: View>: View {
        let populated: Bool
        @ViewBuilder let content: () -> Content

        var body: some View {
            let (container, store) = PreviewSupport.make(populated: populated)
            content()
                .environment(store)
                .environment(store.privacy)
                .modelContainer(container)
        }
    }

    #Preview("Wallet") { PreviewHost(populated: true) { WalletView() } }
    #Preview("Empty wallet") { PreviewHost(populated: false) { OnboardingView() } }
    #Preview("Add document") { PreviewHost(populated: true) { AddDocumentView(preferredHolderID: nil) } }
#endif
