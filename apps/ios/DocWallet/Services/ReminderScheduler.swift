import DocWalletCore
import Foundation
import UserNotifications

struct ReminderInfo: Equatable {
    var documentID: UUID
    var title: String
    var expiryDate: String?
    var daysBefore: Int?
}

@MainActor
protocol ReminderScheduling {
    func update(_ info: ReminderInfo)
    func cancel(documentID: UUID)
}

/// The parts of `UNUserNotificationCenter` the scheduler uses, so tests can control timing.
protocol NotificationCentering: AnyObject {
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(_ request: UNNotificationRequest) async throws
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
}

extension UNUserNotificationCenter: NotificationCentering {}

/// Local notifications only. The reminder day comes from the core's `reminder_date`.
@MainActor
final class NotificationReminderScheduler: ReminderScheduling {
    nonisolated static let hour = 9
    private let center: NotificationCentering
    /// The in-flight scheduling task per document. A newer update or a cancel supersedes it.
    private(set) var pending: [UUID: Task<Void, Never>] = [:]

    init(center: NotificationCentering = UNUserNotificationCenter.current()) {
        self.center = center
    }

    func update(_ info: ReminderInfo) {
        cancel(documentID: info.documentID)
        guard let request = Self.request(for: info, today: ISODay.today, now: .now) else { return }
        pending[info.documentID] = Task { [center] in
            // The authorization prompt can suspend for a long time; a cancel or newer update in
            // the meantime cancels this task, so it must not add a stale request afterwards.
            guard (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true,
                !Task.isCancelled
            else { return }
            try? await center.add(request)
        }
    }

    func cancel(documentID: UUID) {
        pending.removeValue(forKey: documentID)?.cancel()
        center.removePendingNotificationRequests(withIdentifiers: [Self.identifier(documentID)])
    }

    nonisolated static func identifier(_ id: UUID) -> String { "expiry-\(id.uuidString)" }

    /// The notification shows the user's document title and expiry date, never field values.
    /// Dates are civil Gregorian dates, so all date maths uses `ISODay.calendar`, not the user's calendar.
    nonisolated static func request(for info: ReminderInfo, today: String, now: Date) -> UNNotificationRequest? {
        guard let expiry = info.expiryDate, let days = info.daysBefore, days >= 0,
            let day = reminderDate(expiry: expiry, daysBefore: UInt32(days), today: today),
            let reminderDay = ISODay.date(from: day)
        else { return nil }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Document expiring soon")
        content.body = String(localized: "\(info.title) expires on \(ISODay.display(expiry)).")
        content.sound = .default

        let calendar = ISODay.calendar
        var fire = calendar.date(byAdding: .hour, value: hour, to: reminderDay)!
        // The reminder day can be today with 9:00 already gone: use the next morning while that is
        // still before expiry, otherwise fire shortly. A trigger in the past would never fire.
        if fire <= now {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
            guard ISODay.string(from: tomorrow) <= expiry else {
                return UNNotificationRequest(
                    identifier: identifier(info.documentID), content: content,
                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: 60, repeats: false))
            }
            fire = calendar.date(byAdding: .hour, value: hour, to: tomorrow)!
        }
        var components = calendar.dateComponents([.year, .month, .day, .hour], from: fire)
        components.calendar = calendar
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        return UNNotificationRequest(identifier: identifier(info.documentID), content: content, trigger: trigger)
    }
}
