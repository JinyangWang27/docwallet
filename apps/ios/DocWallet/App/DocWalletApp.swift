import SwiftData
import SwiftUI

@main
struct DocWalletApp: App {
    @State private var bootstrap = AppBootstrap.start()

    var body: some Scene {
        WindowGroup {
            switch bootstrap {
            case .ready(let container, let store):
                RootView()
                    .environment(store)
                    .environment(store.privacy)
                    .modelContainer(container)
            case .failed(let message):
                StartupErrorView(message: message)
            }
        }
    }
}

enum AppBootstrap {
    case ready(ModelContainer, WalletStore)
    case failed(String)

    @MainActor
    static func start() -> AppBootstrap {
        do {
            let location = try DataLocation.standard()
            #if DEBUG
                // UI tests start from an empty, isolated directory (never the user's real data).
                if ProcessInfo.processInfo.arguments.contains("-resetTestData"),
                    ProcessInfo.processInfo.environment["DOCWALLET_DATA_SUFFIX"] != nil
                {
                    try? FileManager.default.removeItem(at: location.root)
                }
            #endif
            try location.prepare()
            let schema = Schema(versionedSchema: DocWalletSchema.self)
            let container = try ModelContainer(
                for: schema, migrationPlan: DocWalletMigrationPlan.self,
                configurations: ModelConfiguration(schema: schema, url: location.store))
            let store = WalletStore(
                context: container.mainContext,
                vault: Vault(keyStore: KeychainKeyStore(), markerURL: location.vaultMarker),
                attachmentsDirectory: location.attachments,
                authenticator: LocalAuthenticator(),
                privacy: PrivacySession(),
                reminders: NotificationReminderScheduler())
            return .ready(container, store)
        } catch {
            // Never delete or recreate the store automatically: that could destroy user data.
            return .failed(String(describing: type(of: error)))
        }
    }
}

struct StartupErrorView: View {
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label("DocWallet Couldn't Open Its Data", systemImage: "exclamationmark.triangle")
        } description: {
            Text("Nothing has been changed or deleted. Restart the app or your device and try again. (\(message))")
        }
    }
}
