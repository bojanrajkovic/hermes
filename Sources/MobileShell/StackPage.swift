#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The page that the Stack row opens. It lists the pull requests of the stack, bottom first,
/// under the stack's row. A tap on a pull request shows that pull request's page.
///
/// GitHub returns every member, so the page also lists the merged and closed ones. Until the
/// load finishes, the page lists the members in the account's open list.
struct StackPage: View {
    let pullRequest: PullRequest
    let store: GitHubStore
    @Environment(\.isDemo) private var isDemo
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let members = store.stackMembers(of: pullRequest)
        let error = pullRequest.stack.flatMap { store.stackErrors[$0.stackID] }

        List {
            if let error, !members.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(Theme.Fonts.rowMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if let entry = pullRequest.stack, !members.isEmpty {
                StackRow(stack: PullRequestStack(
                    id: entry.stackID, number: entry.stackNumber, size: entry.size, baseRefName: entry.baseRefName,
                    pullRequests: members
                ))
            }
            ForEach(members) { member in
                let isCurrent = member.key == pullRequest.key
                Button {
                    // Dismissing this page returns to the current member's page. For another member,
                    // the app's `openURL` action then replaces that page with the tapped member's page.
                    dismiss()
                    if !isCurrent { openURL(member.key.appURL) }
                } label: {
                    PullRequestRow(pullRequest: member, closedState: member.state)
                }
                .tint(.primary)
                .contextMenu { LinkActions(url: member.url, title: member.title) }
                .cardRowFill(isCurrent ? Theme.openRowFill : nil)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        // On the folding iPhone, the system puts the bars beside the page, and the rows of a plain
        // list extend to the edge on that side.
        .listStyle(.insetGrouped)
        .overlay {
            if !members.isEmpty {
                EmptyView()
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn't Load the Stack", systemImage: "square.stack.3d.up.slash")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await store.loadStack(of: pullRequest) } }
                }
            } else {
                ProgressView("Loading…")
            }
        }
        .navigationTitle("Stack")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if !isDemo { await store.loadStack(of: pullRequest) }
        }
        // The reload runs in its own task, so it finishes even if SwiftUI cancels the `refreshable` task.
        .refreshable {
            if !isDemo { await Task { await store.loadStack(of: pullRequest) }.value }
        }
    }
}
#endif
