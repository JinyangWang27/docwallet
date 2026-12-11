import SwiftData
import SwiftUI

@main
struct DocWalletApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var bootstrap = AppBootstrap.start()
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.system

    init() {
        _ = AppLanguage.atLaunch
    }

    var body: some Scene {
        WindowGroup {
            Group {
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
            .background(AppearanceApplier(appearance: appearance))
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Document numbers are typed into this app, and a third-party keyboard with full access can send
    /// keystrokes off the device. Only the system keyboards are allowed here.
    func application(
        _ application: UIApplication, shouldAllowExtensionPointIdentifier identifier: UIApplication.ExtensionPointIdentifier
    ) -> Bool {
        identifier != .keyboard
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
                    // One-time tips show again, and settings a test changed go back to their defaults.
                    AppSettings.resetTips()
                    for key in [AppAppearance.key, AutoLock.key] { UserDefaults.standard.removeObject(forKey: key) }
                }
            #endif
            try location.prepare()
            let schema = Schema(versionedSchema: DocWalletSchema.self)
            let container = try ModelContainer(
                for: schema, migrationPlan: DocWalletMigrationPlan.self,
                configurations: ModelConfiguration(schema: schema, url: location.store))
            try location.protectStoreFiles()
            // Normally a no-op: the migration to versions already grouped every attachment. Should anything have
            // been left without a version, it joins its document's first one (metadata only, nothing decrypted).
            try? DocWalletMigrationPlan.groupUnversionedAttachments(in: container.mainContext)
            let store = WalletStore(
                context: container.mainContext,
                vault: Vault(keyStore: KeychainKeyStore(), markerURL: location.vaultMarker),
                attachmentsDirectory: location.attachments,
                authenticator: LocalAuthenticator(),
                privacy: PrivacySession(),
                reminders: NotificationReminderScheduler())
            #if DEBUG
                // App Store screenshots: made-up documents in the isolated UI-test directory only.
                if ProcessInfo.processInfo.arguments.contains("-seedScreenshotData"),
                    ProcessInfo.processInfo.environment["DOCWALLET_DATA_SUFFIX"] != nil,
                    (try? container.mainContext.fetchCount(FetchDescriptor<Holder>())) == 0
                {
                    try ScreenshotSeed.run(store)
                    store.privacy.didUnlock()  // Face ID can't be passed in UI tests; this data is made up
                }
            #endif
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
