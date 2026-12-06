import DocWalletCore
import SwiftUI

struct DocumentIcon: View {
    let type: DocumentType
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: type.symbol)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(type.category.tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct ExpiryBadge: View {
    let status: ExpiryStatus
    var showsNoExpiry = false

    var body: some View {
        if let (text, color) = content {
            Text(text)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .foregroundStyle(color)
                .background(color.opacity(0.15), in: Capsule())
        }
    }

    private var content: (String, Color)? {
        switch status {
        case .noExpiry: showsNoExpiry ? (String(localized: "No expiry"), .secondary) : nil
        case .valid: (String(localized: "Valid"), .green)
        case .expiringSoon(let days):
            days == 0 ? (String(localized: "Expires today"), .orange) : (String(localized: "\(days) days left"), .orange)
        case .expired: (String(localized: "Expired"), .red)
        }
    }
}

struct DocumentRow: View {
    let document: WalletDocument
    var showsHolder = true

    var body: some View {
        HStack(spacing: 12) {
            DocumentIcon(type: document.type)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title).font(.headline).lineLimit(1)
                Text(showsHolder ? "\(document.holderName) · \(document.type.localizedName)" : document.type.localizedName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            ExpiryBadge(status: document.expiryStatus)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Runs protected actions and turns auth/decryption failures into alerts. Passcode is offered only
/// as an explicit choice when biometrics are unavailable, not enrolled or locked out.
@MainActor
@Observable
final class ProtectedActionHandler {
    var authError: AuthError?
    var failureMessage: String?
    private var pending: ((AuthMethod) async throws -> Void)?

    var canUsePasscode: Bool { pending != nil }

    func run(_ action: @escaping (AuthMethod) async throws -> Void) async {
        do {
            try await action(.biometrics)
        } catch {
            handle(error, action)
        }
    }

    func retryWithPasscode() async {
        guard let action = pending else { return }
        pending = nil
        do {
            try await action(.deviceOwner)
        } catch {
            handle(error, nil)
        }
    }

    private func handle(_ error: Error, _ action: ((AuthMethod) async throws -> Void)?) {
        switch error {
        case let auth as AuthError:
            guard auth != .cancelled else { return }
            pending = auth.allowsPasscodeFallback ? action : nil
            authError = auth
        case VaultError.keyMissing:
            failureMessage = String(localized: "The encryption key for this data is missing, so it can't be decrypted.")
        case VaultError.corrupted, AttachmentError.missing:
            failureMessage = String(localized: "This item is damaged or missing and can't be opened. Nothing else is affected.")
        default:
            failureMessage = String(localized: "Something went wrong. Please try again.")
        }
    }
}

extension View {
    func protectedActionAlerts(_ handler: ProtectedActionHandler) -> some View {
        modifier(ProtectedActionAlerts(handler: handler))
    }
}

private struct ProtectedActionAlerts: ViewModifier {
    @Bindable var handler: ProtectedActionHandler

    func body(content: Content) -> some View {
        content
            .alert(
                "Authentication Needed",
                isPresented: Binding(get: { handler.authError != nil }, set: { if !$0 { handler.authError = nil } }),
                presenting: handler.authError
            ) { _ in
                if handler.canUsePasscode {
                    Button("Use Passcode") { Task { await handler.retryWithPasscode() } }
                }
                Button("Cancel", role: .cancel) {}
            } message: { error in
                Text(error.message)
            }
            .alert(
                "Couldn't Open",
                isPresented: Binding(get: { handler.failureMessage != nil }, set: { if !$0 { handler.failureMessage = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(handler.failureMessage ?? "")
            }
    }
}

/// Short confirmation banner, e.g. after a secure copy.
struct Toast: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.1), radius: 8, y: 2)
            .padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityAddTraits(.isStaticText)
    }
}
