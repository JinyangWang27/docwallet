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
    /// Flip to `true` when version 1.0 is live on the App Store. Until then the App Store link is dead (TestFlight
    /// testers would land on an error page), so the Rate and Share rows in Settings stay hidden.
    static let isOnAppStore = false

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
