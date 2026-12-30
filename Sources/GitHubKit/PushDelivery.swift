import Foundation
import os
import UserNotifications

/// Delivers one push to iOS in the notification extension. It loads the text of the notification from
/// GitHub. If the load fails or takes too long, it delivers the push with the relay's own text.
public final class PushDelivery: Sendable {
    private struct Pending {
        let original: UNNotificationContent
        let deliver: (UNNotificationContent) -> Void
    }

    /// Nil after the delivery, because iOS accepts only one.
    private let pending: OSAllocatedUnfairLock<Pending?>
    private static let log = Logger(subsystem: "com.coderinserepeat.hermes", category: "push")

    /// Starts to load the text.
    ///
    /// - Parameter deliver: The handler that iOS gave the extension.
    public init(of original: UNNotificationContent, to deliver: @escaping (UNNotificationContent) -> Void) {
        pending = OSAllocatedUnfairLock(uncheckedState: Pending(original: original, deliver: deliver))
        guard let alert = PushAlert(userInfo: original.userInfo), let user = PushAlert.user(in: original.userInfo) else {
            finish()
            return
        }
        Task {
            do {
                finish(with: try await NotificationText.load(for: alert, user: user))
            } catch {
                Self.log.error("couldn't load a notification's text: \(describe(error), privacy: .public)")
                finish()
            }
        }
    }

    /// Delivers the notification, unless it was already delivered.
    ///
    /// - Parameter text: The text from GitHub. Nil to keep the relay's text.
    public func finish(with text: NotificationText? = nil) {
        let taken = pending.withLockUnchecked { pending in
            defer { pending = nil }
            return pending
        }
        guard let taken else { return }
        guard let text, let content = taken.original.mutableCopy() as? UNMutableNotificationContent else {
            return taken.deliver(taken.original)
        }
        content.show(text)
        taken.deliver(content)
    }
}
