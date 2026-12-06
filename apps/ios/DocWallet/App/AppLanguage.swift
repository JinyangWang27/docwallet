import Foundation

/// The language DocWallet shows, chosen in Settings. "System" follows the iPhone's language order.
///
/// The choice is stored as the app's own `AppleLanguages`, which iOS reads when the app starts, so it takes
/// effect the next time DocWallet opens. It is the same setting as the per-app language in the iOS Settings app.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    private static let key = "AppleLanguages"

    var id: String { rawValue }

    /// Native names, so each language is recognizable whatever language the app is in.
    var nativeName: String? {
        switch self {
        case .system: nil
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }

    /// The choice stored for this app only; the global setting doesn't count.
    static func stored() -> AppLanguage {
        guard let languages = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[key] as? [String],
              let first = languages.first
        else { return .system }
        return AppLanguage(rawValue: first) ?? .system
    }

    static func store(_ language: AppLanguage) {
        if language == .system {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set([language.rawValue], forKey: key)
        }
    }

    /// What this launch was started with, to tell whether a new choice is still waiting for a restart.
    static let atLaunch = stored()
}
