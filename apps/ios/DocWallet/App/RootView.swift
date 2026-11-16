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

    var body: some View {
        Group {
            if !checkedVault {
                Color(.systemGroupedBackground)
            } else if let vaultProblem {
                VaultProblemView(problem: vaultProblem) { self.vaultProblem = store.vaultProblem() }
            } else if holders.isEmpty {
                OnboardingView()
            } else {
                WalletView()
            }
        }
        .background(SceneReader { shield.scene = $0 })
        .onChange(of: scenePhase) { _, phase in
            if PrivacyShield.shouldCover(phase: phase, isAuthenticating: privacy.isAuthenticating) {
                shield.show()
            } else if phase == .active {
                shield.hide()
            }
            if phase == .background { privacy.lock() }
        }
        .task {
            vaultProblem = store.vaultProblem()
            checkedVault = true
            try? store.rescheduleReminders()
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
