import GitHubKit
import UserNotifications

/// The notification extension's entry point. iOS creates one for each push that a relay sends, and shows the
/// notification that `PushDelivery` delivers.
final class NotificationService: UNNotificationServiceExtension {
    private var delivery: PushDelivery?

    override func didReceive(
        _ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        delivery = PushDelivery(of: request.content, to: contentHandler)
    }

    override func serviceExtensionTimeWillExpire() {
        delivery?.finish()
    }
}
