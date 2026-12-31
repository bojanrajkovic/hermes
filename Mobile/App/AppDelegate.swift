import MobileShell
import UIKit
import UserNotifications

/// Passes iOS's calls about notifications to `PushModel`, because SwiftUI can't receive them. One conformance
/// is `@preconcurrency` because iOS calls the notification center's delegate on the main thread, but the
/// protocol isn't marked `@MainActor`.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    /// Sets the notification center's delegate during the launch. If it's set later, iOS drops the tap that
    /// launched the app.
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushModel.shared.registered(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        PushModel.shared.registrationFailed(error)
    }

    func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        await PushModel.shared.refresh(for: userInfo) ? .newData : .noData
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(PushModel.shared.presentation(of: notification.request.content))
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        PushModel.shared.open(response.notification.request.content)
        completionHandler()
    }
}
