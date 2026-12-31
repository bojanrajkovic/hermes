#if os(iOS)
import GitHubKit
import HermesUI
import SwiftUI

/// The sheet where the user turns notifications on or off, and picks what to be notified about. When
/// notifications are turned off in iOS's settings, or no relay sends them, a message replaces the switches.
struct NotificationsView: View {
    let model: PushModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                if model.isAvailable {
                    if model.permission == .denied { denied } else { switches }
                }
            }
            .animation(.default, value: model.isOn)
            .overlay {
                if !model.isAvailable {
                    ContentUnavailableView(
                        "No Notifications", systemImage: "bell.slash",
                        description: Text("Notifications come from a relay, and none of your relays sends them.")
                    )
                }
            }
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private var denied: some View {
        Section {
            VStack(alignment: .leading, spacing: Theme.rowGlyphSpacing) {
                Text("Notifications are turned off for Hermes in Settings.")
                Button("Open Settings") { openURL(URL(string: UIApplication.openNotificationSettingsURLString)!) }
                    .buttonStyle(.bordered)
            }
            .padding(.vertical, Theme.rowVerticalPadding)
        }
    }

    @ViewBuilder
    private var switches: some View {
        Section {
            Toggle("Allow Notifications", isOn: Binding { model.isOn == true } set: { model.turn(on: $0) })
        } footer: {
            Text("Your relay sends Apple only IDs. This \(UIDevice.current.model) loads each notification's text from GitHub.")
        }
        if model.isOn == true { NotificationSwitches(reasons: Bindable(model.choices).reasons) }
    }
}
#endif
