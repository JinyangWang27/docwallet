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
            .background(
                LinearGradient(
                    colors: [type.category.cardColors.top, type.category.cardColors.bottom], startPoint: .top,
                    endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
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

    /// The status in words, or `nil` when there's nothing to say (no expiry date).
    static func text(for status: ExpiryStatus) -> String? {
        switch status {
        case .noExpiry: nil
        case .valid: String(localized: "Valid")
        case .expiringSoon(let days):
            days == 0 ? String(localized: "Expires today") : String(localized: "\(days) days left")
        case .expired: String(localized: "Expired")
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

/// A document as a card: type colour and symbol, title, holder and expiry. Shows only plaintext metadata,
/// never a protected value, so it is safe in lists, search results and the app switcher's snapshot.
struct DocumentCard: View {
    enum Style { case row, header }

    let document: WalletDocument
    var style = Style.row
    var showsHolder = true
    @Environment(\.dynamicTypeSize) private var typeSize

    private var colors: (top: Color, bottom: Color) { document.type.category.cardColors }
    private var showsTypeName: Bool { document.title != document.type.localizedName }

    var body: some View {
        VStack(alignment: .leading, spacing: style == .header ? 14 : 10) {
            topRow
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title)
                    .font(style == .header ? .title2.bold() : .title3.bold())
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    .multilineTextAlignment(.leading)
                if let detail {
                    // Wraps in full: a cut-off line could hide the one value that tells two cards apart.
                    Text(detail)
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .opacity(0.92)
                }
            }
            bottomRow
        }
        .foregroundStyle(.white)
        .padding(style == .header ? 20 : 16)
        .frame(maxWidth: .infinity, minHeight: style == .header ? 150 : 120, alignment: .topLeading)
        .background { background }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: colors.bottom.opacity(0.25), radius: 8, y: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
    }

    /// The values that tell documents of one type apart ("Bachelor of Engineering · University of Example"),
    /// from the fields the core names for the card. Unprotected values only: a field the user protected stays
    /// off the card.
    var detail: String? {
        let values = document.type.template.cardKeys.compactMap { key -> String? in
            guard let field = document.fields.first(where: { $0.key == key }), !field.isProtected,
                let value = field.plainValue?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty
            else { return nil }
            if FieldKind(rawValue: field.kindRaw) == .country,
                let name = LanguageNames.appLocale.localizedString(forRegionCode: value)
            {
                return name
            }
            return value
        }
        // A value the title already shows isn't repeated.
        let shown = values.filter { $0.localizedCaseInsensitiveCompare(document.title) != .orderedSame }
        return shown.isEmpty ? nil : shown.joined(separator: " · ")
    }

    private var topRow: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            HStack(spacing: 6) {
                Image(systemName: document.type.symbol)
                // The title already names the type when it is the type's name.
                if showsTypeName { Text(document.type.localizedName) }
            }
            .font(.subheadline.weight(.semibold))
            .opacity(0.9)
            .accessibilityHidden(true)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            CardExpiryBadge(status: document.expiryStatus)
        }
    }

    private var bottomRow: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            if showsHolder {
                HStack(spacing: 6) {
                    Image(systemName: "person.fill")
                    Text(document.holderName).lineLimit(1)
                }
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if let expiry = document.expiryDate {
                Text("Expires \(ISODay.display(expiry))").lineLimit(1)
            } else if document.type.template.expiryDateKey == nil {
                EmptyView()
            } else {
                Text("No expiry date").lineLimit(1)
            }
        }
        .font(.subheadline)
        .opacity(0.92)
    }

    private var background: some View {
        ZStack(alignment: .bottomTrailing) {
            LinearGradient(colors: [colors.top, colors.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: document.type.symbol)
                .font(.system(size: style == .header ? 120 : 90, weight: .bold))
                .foregroundStyle(.white.opacity(0.08))
                .offset(x: 18, y: 22)
                .accessibilityHidden(true)
        }
    }

    private var accessibilityText: String {
        var parts = [document.title]
        if let detail { parts.append(detail) }
        if showsTypeName { parts.append(document.type.localizedName) }
        if showsHolder { parts.append(document.holderName) }
        if let expiry = document.expiryDate { parts.append(String(localized: "Expires \(ISODay.display(expiry))")) }
        if let status = ExpiryBadge.text(for: document.expiryStatus) { parts.append(status) }
        return parts.joined(separator: ", ")
    }
}

/// Expiry status on a coloured card: each state has its own shape and fill, so it reads without colour too.
struct CardExpiryBadge: View {
    let status: ExpiryStatus

    var body: some View {
        if let text = ExpiryBadge.text(for: status) {
            let (symbol, fill, ink): (String, Color, Color) =
                switch status {
                case .expired: ("xmark.octagon.fill", Color(hex: 0xD70015), .white)
                case .expiringSoon: ("exclamationmark.triangle.fill", Color(hex: 0xFFD60A), .black)
                default: ("checkmark.seal.fill", .white.opacity(0.22), .white)
                }
            HStack(spacing: 4) {
                Image(systemName: symbol).foregroundColor(ink)
                Text(text).foregroundColor(ink).lineLimit(1)
            }
            .font(.caption.weight(.bold))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(fill, in: Capsule())
            .fixedSize()
        }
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
