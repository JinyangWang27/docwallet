import Foundation
import Observation

/// Temporary reveal state. Everything here is cleared when the app leaves the foreground.
@MainActor
@Observable
final class PrivacySession {
    nonisolated static let revealDuration: Duration = .seconds(30)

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

    func lock() {
        revealed.removeAll()
        timers.values.forEach { $0.cancel() }
        timers.removeAll()
        lockGeneration += 1
    }
}

enum AppSettings {
    static let reminderDaysKey = "defaultReminderDays"
    static let clipboardSecondsKey = "clipboardSeconds"
    /// `timeIntervalSince1970` of the last backup the user saved; 0 when there has never been one.
    static let lastBackupKey = "lastBackupAt"
    /// Ids of documents restored from a file since the last backup. They keep their original modification
    /// dates, so a date comparison alone would not show that the last backup lacks them.
    static let restoredSinceBackupKey = "restoredSinceBackup"

    static var defaultReminderDays: Int {
        UserDefaults.standard.object(forKey: reminderDaysKey) as? Int ?? 30
    }

    static var clipboardSeconds: Int {
        UserDefaults.standard.object(forKey: clipboardSecondsKey) as? Int ?? Int(SecureClipboard.defaultExpiry)
    }

    static let reminderChoices = [7, 14, 30, 60, 90]
    /// Range for a custom reminder: up to a year ahead (renewals and 6-month validity rules need lead time).
    static let customReminderRange = 1...365
    static let clipboardChoices = [30, 60, 120, 300]
}
