#if os(iOS)
import GitHubKit
import HermesUI
import SwiftUI

/// The sheet where the user turns notifications on or off, and picks what to be notified about. When
/// notifications are turned off in iOS's settings, or no relay sends them, a message replaces the switches.
struct NotificationsView: View {
    @Bindable var model: PushModel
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
        if model.isOn == true {
            Section("Reviews you owe") {
                toggle(.alert(.reviewRequested), "Review requested", detail: "Someone asks you by name")
                toggle(.alert(.teamReviewRequested), "Team review requested", detail: "A team you're on is asked")
                toggle(.state(.newCommits), "New commits after your review")
            }
            Section("Your pull requests") {
                toggle(.alert(.review), "Reviews", detail: "Approved, changes requested, or commented")
                toggle(.alert(.comment), "Comments")
                toggle(.alert(.checksFailed), "Checks failed")
                toggle(.state(.readyToMerge), "Ready to merge")
                toggle(.state(.conflicts), "Conflicts or needs rebase")
            }
            Section("Everywhere") {
                toggle(.alert(.mention), "Mentions", detail: "@you in any pull request or issue")
            }
        }
    }

    private func toggle(_ reason: PushReason, _ title: String, detail: String? = nil) -> some View {
        Toggle(isOn: $model.reasons[contains: reason]) {
            VStack(alignment: .leading, spacing: Theme.rowDetailSpacing) {
                Text(title)
                if let detail { Text(detail).font(Theme.Fonts.rowSummary).foregroundStyle(.secondary) }
            }
        }
    }
}

extension Set {
    /// Whether the set contains `member`. Setting it adds or removes the member.
    fileprivate subscript(contains member: Element) -> Bool {
        get { contains(member) }
        set { if newValue { insert(member) } else { remove(member) } }
    }
}
#endif
