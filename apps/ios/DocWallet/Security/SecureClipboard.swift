import UIKit
import UniformTypeIdentifiers

protocol PasteboardWriting: AnyObject {
    func setItems(_ items: [[String: Any]], options: [UIPasteboard.OptionsKey: Any])
}

extension UIPasteboard: PasteboardWriting {}

/// Local-only, expiring clipboard writes. Expiry cannot recall a value another app has already read or pasted.
struct SecureClipboard {
    static let defaultExpiry: TimeInterval = 60
    var pasteboard: PasteboardWriting = UIPasteboard.general
    var expiry: TimeInterval = SecureClipboard.defaultExpiry

    func copy(_ value: String, now: Date = .now) {
        pasteboard.setItems(
            [[UTType.utf8PlainText.identifier: value]],
            options: [.localOnly: true, .expirationDate: now.addingTimeInterval(expiry)]
        )
    }
}
