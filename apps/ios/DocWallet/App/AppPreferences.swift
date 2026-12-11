import DocWalletCore
import SwiftUI
import UIKit

/// Light or dark, chosen in Settings. "System" follows the device setting.
///
/// Applied as `overrideUserInterfaceStyle` on every window of every scene, so sheets, iPad windows and the
/// lock and privacy windows (separate `UIWindow`s) all follow it, not only the main view hierarchy.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let key = "appearance"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    static func current(in defaults: UserDefaults = .standard) -> AppAppearance {
        defaults.string(forKey: key).flatMap(AppAppearance.init(rawValue:)) ?? .system
    }

    /// Applies the stored choice to every window the app has open.
    @MainActor
    static func applyToAllWindows(_ style: UIUserInterfaceStyle = current().interfaceStyle) {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }
}

/// How long DocWallet may stay in the background before it locks, chosen in Settings.
enum AutoLock: Int, CaseIterable, Identifiable {
    case immediately = 0
    case oneMinute = 60
    case fiveMinutes = 300
    case fifteenMinutes = 900

    static let key = "autoLockSeconds"
    static let defaultChoice = AutoLock.fiveMinutes

    var id: Int { rawValue }
    var seconds: TimeInterval { TimeInterval(rawValue) }

    var title: LocalizedStringKey {
        switch self {
        case .immediately: "Immediately"
        case .oneMinute: "After 1 minute"
        case .fiveMinutes: "After 5 minutes"
        case .fifteenMinutes: "After 15 minutes"
        }
    }

    /// The stored choice; a missing or unknown value means the default.
    static func current(in defaults: UserDefaults = .standard) -> AutoLock {
        (defaults.object(forKey: key) as? Int).flatMap(AutoLock.init(rawValue:)) ?? defaultChoice
    }
}

/// Addresses the app hands to the system (Safari, Mail, the share sheet). DocWallet itself never connects
/// to any of them.
enum AppLinks {
    static let appStore = URL(string: "https://apps.apple.com/app/id6826170141")!
    static let website = URL(string: "https://jinyangwang27.github.io/docwallet/")!
    static let contactAddress = "jinyang.wang27@outlook.com"

    /// The website has English pages at the root and Simplified Chinese ones under `zh/`.
    static func page(_ name: String, chinese: Bool = usesChinese) -> URL {
        website.appending(path: chinese ? "zh/\(name)" : name)
    }

    static var privacyPolicy: URL { page("privacy.html") }
    static var support: URL { page("support.html") }

    /// Whether the app is showing Simplified Chinese (the language it resolved at launch).
    static var usesChinese: Bool { Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }

    /// A `mailto:` link with a fixed subject and only the app and system versions in the body. Nothing from the
    /// wallet (names, documents, field values) is ever added.
    static func feedbackMail(appVersion: String = version, systemVersion: String = UIDevice.current.systemVersion) -> URL {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = contactAddress
        let note = String(localized: "Please don't include document numbers or other personal details.")
        let body = "\n\n\n—\n\(note)\nDocWallet \(appVersion) · iOS \(systemVersion)"
        components.queryItems = [
            URLQueryItem(name: "subject", value: "DocWallet feedback"),
            URLQueryItem(name: "body", value: body),
        ]
        return components.url!
    }
}

enum AppSettings {
    /// Time the user closed the home screen backup banner; it stays hidden for `backupBannerSnooze`.
    static let backupBannerDismissedKey = "backupBannerDismissedAt"
    static let collapsedSectionsKey = "collapsedHomeSections"
    /// The detail screen's tip about protected details and copying has been dismissed.
    static let protectionTipDismissedKey = "protectionTipDismissed"
    static let backupBannerSnooze: TimeInterval = 14 * 86_400
    static let clipboardSecondsKey = "clipboardSeconds"
    /// `timeIntervalSince1970` of the last backup the user saved; 0 when there has never been one.
    static let lastBackupKey = "lastBackupAt"
    /// Ids of documents restored from a file since the last backup. They keep their original modification
    /// dates, so a date comparison alone would not show that the last backup lacks them.
    static let restoredSinceBackupKey = "restoredSinceBackup"

    static func reminderDaysKey(for type: DocumentType) -> String { "reminderDays.\(type.rawValue)" }

    /// The core's suggestion for a type, or nil for types that don't expire.
    static func suggestedReminderDays(for type: DocumentType) -> Int? {
        DocWalletCore.suggestedReminderDays(documentType: type).map(Int.init)
    }

    /// Lead time new documents of this type start with: the user's choice in Settings, else the suggestion.
    static func defaultReminderDays(for type: DocumentType) -> Int? {
        guard let suggested = suggestedReminderDays(for: type) else { return nil }
        return UserDefaults.standard.object(forKey: reminderDaysKey(for: type)) as? Int ?? suggested
    }

    static var clipboardSeconds: Int {
        UserDefaults.standard.object(forKey: clipboardSecondsKey) as? Int ?? Int(SecureClipboard.defaultExpiry)
    }

    static let reminderChoices = [7, 14, 30, 60, 90, 180]
    /// Range for a custom reminder: up to a year ahead (renewals and 6-month validity rules need lead time).
    static let customReminderRange = 1...365
    static let clipboardChoices = [30, 60, 120, 300]
}

extension AppSettings {
    /// Every one-time tip's "dismissed" flag. Add new tips here so Settings → Show Tips Again brings them back.
    static let oneTimeTipKeys = [protectionTipDismissedKey]

    static func resetTips(in defaults: UserDefaults = .standard) {
        oneTimeTipKeys.forEach(defaults.removeObject(forKey:))
    }
}

/// Keeps the window this view is in, and every other window of the app, in the chosen appearance.
struct AppearanceApplier: UIViewRepresentable {
    let appearance: AppAppearance

    func makeUIView(context: Context) -> Probe { Probe(style: appearance.interfaceStyle) }

    func updateUIView(_ view: Probe, context: Context) {
        view.style = appearance.interfaceStyle
        AppAppearance.applyToAllWindows(appearance.interfaceStyle)
    }

    final class Probe: UIView {
        var style: UIUserInterfaceStyle {
            didSet { window?.overrideUserInterfaceStyle = style }
        }

        init(style: UIUserInterfaceStyle) {
            self.style = style
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.overrideUserInterfaceStyle = style
        }
    }
}
