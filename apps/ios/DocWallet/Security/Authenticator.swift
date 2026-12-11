import Foundation
import LocalAuthentication

enum AuthMethod: Equatable {
    /// Face ID / Touch ID only. The default for the app unlock, backup export and any protected action
    /// that authenticates while locked.
    case biometrics
    /// Biometrics or device passcode. Only used when the user explicitly picks "Use Passcode"
    /// after biometrics turned out to be unavailable, not enrolled or locked out.
    case deviceOwner
}

enum AuthError: Error, Equatable {
    case cancelled
    case failed
    case biometryUnavailable
    case biometryNotEnrolled
    case biometryLockout
    case passcodeNotSet
    case other

    /// Errors where offering the explicit passcode route makes sense.
    var allowsPasscodeFallback: Bool {
        [.biometryUnavailable, .biometryNotEnrolled, .biometryLockout].contains(self)
    }

    var message: String {
        switch self {
        case .cancelled: String(localized: "Authentication was cancelled.")
        case .failed: String(localized: "Authentication failed.")
        case .biometryUnavailable: String(localized: "\(Biometry.name) isn't available on this device.")
        case .biometryNotEnrolled: String(localized: "\(Biometry.name) isn't set up. Set it up in Settings, or use your passcode.")
        case .biometryLockout: String(localized: "\(Biometry.name) is locked after too many attempts. Use your passcode to continue.")
        case .passcodeNotSet: String(localized: "Set a device passcode in Settings to protect your documents.")
        case .other: String(localized: "Authentication isn't available right now.")
        }
    }
}

/// What this device calls its biometrics, for copy: Face ID, Touch ID (many iPads, iPhone SE) or Optic ID.
enum Biometry {
    private static let type: LABiometryType = {
        let context = LAContext()
        // `biometryType` is only set once a policy has been evaluated for availability.
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType
    }()

    static var name: String {
        switch type {
        case .touchID: String(localized: "Touch ID")
        case .opticID: String(localized: "Optic ID")
        default: String(localized: "Face ID")
        }
    }

    static var symbol: String {
        switch type {
        case .touchID: "touchid"
        case .opticID: "opticid"
        default: "faceid"
        }
    }
}

protocol Authenticating {
    func authenticate(reason: String, method: AuthMethod) async throws
}

/// A fresh `LAContext` every call, so no earlier success is ever reused. The app calls it once per session to
/// unlock (`WalletStore.unlock`), for every backup export, and for a protected action only while locked.
struct LocalAuthenticator: Authenticating {
    func authenticate(reason: String, method: AuthMethod) async throws {
        let context = LAContext()
        let policy: LAPolicy
        switch method {
        case .biometrics:
            policy = .deviceOwnerAuthenticationWithBiometrics
            context.localizedFallbackTitle = ""  // hide the implicit "Enter Passcode" button
        case .deviceOwner:
            policy = .deviceOwnerAuthentication
        }
        var error: NSError?
        guard context.canEvaluatePolicy(policy, error: &error) else {
            throw Self.map(error)
        }
        do {
            try await context.evaluatePolicy(policy, localizedReason: reason)
        } catch {
            throw Self.map(error as NSError)
        }
    }

    static func map(_ error: NSError?) -> AuthError {
        guard let error, error.domain == LAError.errorDomain else { return .other }
        switch LAError.Code(rawValue: error.code) {
        case .userCancel, .appCancel, .systemCancel, .userFallback: return .cancelled
        case .authenticationFailed: return .failed
        case .biometryNotAvailable: return .biometryUnavailable
        case .biometryNotEnrolled: return .biometryNotEnrolled
        case .biometryLockout: return .biometryLockout
        case .passcodeNotSet: return .passcodeNotSet
        default: return .other
        }
    }
}
