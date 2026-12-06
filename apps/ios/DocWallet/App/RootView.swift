import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(WalletStore.self) private var store
    @Environment(PrivacySession.self) private var privacy
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \Holder.createdAt) private var holders: [Holder]
    @State private var vaultProblem: VaultError?
    @State private var checkedVault = false
    @State private var shield = PrivacyShield()
    @State private var lockShield = LockShield()
    /// Ask for biometrics by itself once when the lock first shows while active, then only after a real trip
    /// to the background. The prompt itself makes the scene inactive and then active, so reacting to every
    /// `.active` would re-prompt after a cancel, forever.
    @State private var autoPrompted = false
    @State private var returningFromBackground = false

    var body: some View {
        Group {
            if !checkedVault {
                Color(.systemGroupedBackground)
            } else if let vaultProblem {
                VaultProblemView(problem: vaultProblem) { self.vaultProblem = store.vaultProblem() }
            } else if holders.isEmpty {
                OnboardingView()
                    .onAppear { privacy.unlockEmptyWallet() }
            } else if privacy.hasUnlocked {
                // Kept alive under the lock window after a relock, so unsaved edits survive it.
                WalletView()
            } else {
                Color(.systemGroupedBackground)  // nothing is rendered before the first unlock
            }
        }
        .background(SceneReader {
            shield.scene = $0
            lockShield.scene = $0
        })
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                privacy.didEnterBackground()
                returningFromBackground = true
            case .active:
                privacy.didBecomeActive()
                // An empty wallet has nothing to protect: a relock while away (e.g. auto-lock "Immediately" during
                // onboarding) must not make creating the first person ask for authentication.
                if holders.isEmpty { privacy.unlockEmptyWallet() }
            default: break
            }
            // Lock before uncovering, so content never shows between the privacy cover and the lock.
            updateLock()
            if PrivacyShield.shouldCover(phase: phase, isAuthenticating: privacy.isAuthenticating) {
                shield.show()
            } else if phase == .active {
                shield.hide()
            }
        }
        .onChange(of: privacy.isUnlocked) { updateLock() }
        .onChange(of: holders.isEmpty) { updateLock() }
        .onChange(of: vaultProblem == nil) { updateLock() }
        .task {
            vaultProblem = store.vaultProblem()
            checkedVault = true
            updateLock()
            try? store.rescheduleReminders()
        }
    }

    private var needsLock: Bool {
        checkedVault && vaultProblem == nil && !holders.isEmpty && !privacy.isUnlocked
    }

    private func updateLock() {
        guard needsLock else {
            lockShield.hide()
            autoPrompted = false
            return
        }
        lockShield.show(store: store, privacy: privacy)
        if scenePhase == .active, !autoPrompted || returningFromBackground {
            autoPrompted = true
            returningFromBackground = false
            privacy.unlockRequested = true
        }
    }
}

/// A window above all app content (sheets included) while the app is locked, so whatever is open
/// underneath, including an unsaved draft, survives until the unlock. The privacy cover sits above it.
@MainActor
final class LockShield {
    private var window: UIWindow?
    weak var scene: UIWindowScene?

    func show(store: WalletStore, privacy: PrivacySession) {
        guard window == nil,
            let scene = scene ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert
        window.overrideUserInterfaceStyle = AppAppearance.current().interfaceStyle
        let host = UIHostingController(rootView: LockView().environment(store).environment(privacy))
        host.view.accessibilityViewIsModal = true
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}

/// The lock screen. Asks for biometrics when `RootView` requests it and when the button is tapped; the
/// passcode is offered only as an explicit choice after biometrics fail.
struct LockView: View {
    @Environment(WalletStore.self) private var store
    @Environment(PrivacySession.self) private var privacy
    @State private var handler = ProtectedActionHandler()
    @State private var unlocking = false

    var body: some View {
        ContentUnavailableView {
            Label("DocWallet Is Locked", systemImage: "lock.fill")
        } description: {
            Text("Unlock with \(Biometry.name) to see your documents.")
        } actions: {
            Button {
                unlock()
            } label: {
                Label("Unlock with \(Biometry.name)", systemImage: Biometry.symbol)
            }
            .buttonStyle(.borderedProminent)
            .disabled(unlocking)
            .accessibilityIdentifier("unlock")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .protectedActionAlerts(handler)
        .onAppear(perform: consumeRequest)
        .onChange(of: privacy.unlockRequested) { consumeRequest() }
    }

    private func consumeRequest() {
        guard privacy.unlockRequested else { return }
        privacy.unlockRequested = false
        unlock()
    }

    private func unlock() {
        guard !unlocking else { return }
        unlocking = true
        Task {
            defer { unlocking = false }
            await handler.run { method in try await store.unlock(method: method) }
        }
    }
}

/// Tells the shield which window scene this view is in, so each iPad window covers itself.
private struct SceneReader: UIViewRepresentable {
    let onChange: (UIWindowScene?) -> Void

    func makeUIView(context: Context) -> Probe { Probe(onChange: onChange) }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        let onChange: (UIWindowScene?) -> Void

        init(onChange: @escaping (UIWindowScene?) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onChange(window?.windowScene)
        }
    }
}

/// A window above all app content, including sheets and full-screen covers, in this view's own scene.
@MainActor
final class PrivacyShield {
    private var window: UIWindow?
    /// The scene to cover. Each window (iPad) has its own `RootView` and shield.
    weak var scene: UIWindowScene?

    /// Cover everything (sheets included) for the app-switcher snapshot. The only exception is the brief
    /// `.inactive` caused by the Face ID prompt; going to the background always covers.
    nonisolated static func shouldCover(phase: ScenePhase, isAuthenticating: Bool) -> Bool {
        switch phase {
        case .active: false
        case .background: true
        default: !isAuthenticating
        }
    }

    func show() {
        guard window == nil,
            let scene = scene ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.overrideUserInterfaceStyle = AppAppearance.current().interfaceStyle
        window.rootViewController = UIHostingController(rootView: PrivacyCover())
        window.isHidden = false
        self.window = window
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}

struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.background)
            VStack(spacing: 12) {
                Image(systemName: "wallet.pass.fill").font(.system(size: 48)).foregroundStyle(.tint)
                Text("DocWallet").font(.title2.bold())
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct VaultProblemView: View {
    @Environment(WalletStore.self) private var store
    let problem: VaultError
    let retry: () -> Void
    @State private var confirmErase = false
    @State private var eraseFailed = false

    var body: some View {
        ContentUnavailableView {
            Label("Encryption Key Unavailable", systemImage: "key.slash")
        } description: {
            if problem == .keyMissing {
                Text("DocWallet's encryption key is no longer in this device's Keychain, so your saved documents can't be decrypted. This can happen after the device was reset or restored. Nothing has been deleted.")
            } else {
                Text("DocWallet can't read its encryption key right now. Make sure the device is unlocked, then try again.")
            }
        } actions: {
            Button("Try Again", action: retry).buttonStyle(.borderedProminent)
            if problem == .keyMissing {
                Button("Erase All Data and Start Over", role: .destructive) { confirmErase = true }
            }
        }
        .confirmationDialog("Erase all DocWallet data?", isPresented: $confirmErase, titleVisibility: .visible) {
            Button("Erase Everything", role: .destructive) {
                do { try store.eraseEverything() } catch { eraseFailed = true }
                retry()
            }
        } message: {
            Text("The encrypted documents can't be recovered without their key. You can restore from an encrypted backup afterwards.")
        }
        .alert("Couldn't Erase Everything", isPresented: $eraseFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Some data may still be on this device. Restart DocWallet and try again.")
        }
    }
}
