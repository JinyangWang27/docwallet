import Foundation
import LocalAuthentication

enum AuthMethod: Equatable {
    /// Face ID / Touch ID only. The default for every protected action.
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
        case .biometryUnavailable: String(localized: "Face ID isn't available on this device.")
        case .biometryNotEnrolled: String(localized: "Face ID isn't set up. Set it up in Settings, or use your passcode.")
        case .biometryLockout: String(localized: "Face ID is locked after too many attempts. Use your passcode to continue.")
        case .passcodeNotSet: String(localized: "Set a device passcode in Settings to protect your documents.")
        case .other: String(localized: "Authentication isn't available right now.")
        }
    }
}

protocol Authenticating {
    func authenticate(reason: String, method: AuthMethod) async throws
}

/// Per-action authentication: a fresh `LAContext` every call, so no earlier success is ever reused.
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
