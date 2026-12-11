import DocWalletCore
import Foundation
import Observation

/// App unlock and on-screen reveal state.
///
/// The app is unlocked with one authentication when it opens; while unlocked, protected values are shown and
/// copied without asking again. Leaving the app for the auto-lock delay chosen in Settings (`AutoLock`) or longer
/// locks it; with "Immediately" it locks as soon as it goes to the background. Revealed plaintext is always
/// dropped when the app goes to the background and decrypted again on return.
@MainActor
@Observable
final class PrivacySession {
    nonisolated static let revealDuration: Duration = .seconds(30)
    /// How long the app may stay in the background before it asks to be unlocked again. Read on every trip
    /// to the background, so a new choice in Settings applies at once.
    @ObservationIgnored let relockAfter: () -> TimeInterval

    init(relockAfter: @escaping () -> TimeInterval = { AutoLock.current().seconds }) {
        self.relockAfter = relockAfter
    }

    /// Unlocked by authenticating once (`WalletStore.unlock`). Starts locked on every launch.
    private(set) var isUnlocked = false
    /// Whether this launch has been unlocked before. Until then nothing renders behind the lock; after a
    /// relock, the screens (and any unsaved draft) stay alive under the lock window.
    private(set) var hasUnlocked = false
    /// Set when the lock screen should ask for biometrics by itself; the lock screen consumes it.
    var unlockRequested = false
    /// The eye toggle: masks protected values while unlocked. Every unlock starts with values shown.
    var hidesValues = false
    /// When the app went to the background, on a monotonic clock that keeps counting while the device sleeps.
    /// Not the wall clock: setting the device's time back must not shorten the time away.
    @ObservationIgnored private var backgroundedAt: ContinuousClock.Instant?

    private(set) var revealed: [UUID: String] = [:]
    /// Incremented on every lock; views holding decrypted content (attachment previews) drop it on change.
    private(set) var lockGeneration = 0
    /// True while a system authentication prompt is up, so the privacy cover doesn't flash over it.
    var isAuthenticating = false
    /// One auto-hide timer per field; every reveal gets a fresh, full duration.
    @ObservationIgnored private var timers: [UUID: Task<Void, Never>] = [:]

    func reveal(_ value: String, for id: UUID, for duration: Duration = revealDuration) {
        revealed[id] = value
        timers[id]?.cancel()
        timers[id] = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.hide(id)
        }
    }

    func hide(_ id: UUID) {
        revealed[id] = nil
        timers.removeValue(forKey: id)?.cancel()
    }

    func didUnlock() {
        isUnlocked = true
        hasUnlocked = true
        hidesValues = false
        unlockRequested = false
    }

    /// Nothing protected exists yet (no people or documents), so there is nothing to unlock.
    func unlockEmptyWallet() {
        if !isUnlocked { didUnlock() }
    }

    func didEnterBackground(at now: ContinuousClock.Instant = .now) {
        if backgroundedAt == nil { backgroundedAt = now }
        if Self.shouldRelock(awayFor: 0, relockAfter: relockAfter()) {
            relock()  // "Immediately": locked before the app is even out of sight
        } else {
            lock()
        }
    }

    func didBecomeActive(at now: ContinuousClock.Instant = .now) {
        defer { backgroundedAt = nil }
        if let backgroundedAt,
            Self.shouldRelock(awayFor: Self.seconds(now - backgroundedAt), relockAfter: relockAfter())
        {
            relock()
        }
    }

    /// The relock decision: time away has reached the delay. A delay of 0 ("Immediately") relocks on any trip to
    /// the background. A negative or unknown (NaN) time away fails closed and relocks.
    nonisolated static func shouldRelock(awayFor elapsed: TimeInterval, relockAfter delay: TimeInterval) -> Bool {
        delay <= 0 || !(elapsed >= 0) || elapsed >= delay
    }

    private nonisolated static func seconds(_ duration: Duration) -> TimeInterval {
        let (seconds, attoseconds) = duration.components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }

    func relock() {
        isUnlocked = false
        lock()
    }

    /// Shows a value until it is hidden or the app locks, without the auto-hide timer of `reveal`.
    func show(_ value: String, for id: UUID) {
        timers.removeValue(forKey: id)?.cancel()
        revealed[id] = value
    }

    /// Drops revealed plaintext (views re-decrypt while unlocked). Does not change `isUnlocked`.
    func lock() {
        revealed.removeAll()
        timers.values.forEach { $0.cancel() }
        timers.removeAll()
        lockGeneration += 1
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
