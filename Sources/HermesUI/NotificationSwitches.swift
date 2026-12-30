import GitHubKit
import SwiftUI

/// The switches for the reasons to notify the user, in three sections. Both apps show this view in their
/// notification settings.
public struct NotificationSwitches: View {
    /// The reasons whose switches are on.
    @Binding var reasons: Set<PushReason>

    public init(reasons: Binding<Set<PushReason>>) {
        _reasons = reasons
    }

    public var body: some View {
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

    private func toggle(_ reason: PushReason, _ title: String, detail: String? = nil) -> some View {
        Toggle(isOn: $reasons[contains: reason]) {
            #if os(macOS)
            // A grouped form shows the second text as a caption, as in the other panes of Settings.
            Text(title)
            if let detail { Text(detail) }
            #else
            VStack(alignment: .leading, spacing: Theme.rowDetailSpacing) {
                Text(title)
                if let detail { Text(detail).font(Theme.Fonts.rowSummary).foregroundStyle(.secondary) }
            }
            #endif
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
