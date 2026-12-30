import HermesUI
import SwiftUI

/// The Notifications pane of Settings. When no relay can send reasons, a message replaces the switches.
struct NotificationSettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        let notifier = store.notifier
        if notifier.isAvailable {
            Form {
                AllowNotificationsSection()
                if notifier.choices.isOn == true, !notifier.isDenied {
                    NotificationSwitches(reasons: Bindable(notifier.choices).reasons)
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView(
                "No Notifications", systemImage: "bell.slash",
                description: Text("Notifications come from a relay, and none of your relays sends them.")
            )
        }
    }
}

/// The switch for all notifications. When the user turned them off in System Settings, a button that opens the
/// setting replaces the switch. Settings and first-run setup both show this section.
struct AllowNotificationsSection: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openURL) private var openURL

    var body: some View {
        let notifier = store.notifier
        Section {
            if notifier.isDenied {
                LabeledContent("Notifications are turned off for Hermes in System Settings.") {
                    Button("Open System Settings") { openURL(Self.systemSettings) }
                }
            } else {
                Toggle("Allow Notifications", isOn: Binding { notifier.choices.isOn == true } set: { notifier.turn(on: $0) })
            }
        }
    }

    /// The page for Hermes in the Notifications section of System Settings.
    private static let systemSettings = URL(
        string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")"
    )!
}
