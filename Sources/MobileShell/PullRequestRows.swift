#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The rows of a pull request list. A single pull request is one row, and a stack is a header
/// row with the stack's pull requests indented under the header. A tap on a pull request's
/// row opens that pull request.
struct PullRequestRows: View {
    let groups: [PullRequestGroup]
    /// The pull request that the list's tab has open.
    @Binding var open: ItemKey?
    /// The attention inbox's reason for each pull request, by node ID.
    var reasons: [String: AttentionReason] = [:]
    @Environment(\.isListPane) private var isListPane

    var body: some View {
        ForEach(groups) { group in
            switch group {
            case .single(let pullRequest):
                row(pullRequest)
            case .stack(let stack):
                StackRow(stack: stack)
                    .cardRowFill(Color(.quaternarySystemFill))
                ForEach(stack.pullRequests) { row($0).padding(.leading, Theme.stackIndent) }
            }
        }
    }

    private func row(_ pullRequest: PullRequest) -> some View {
        Button {
            open = pullRequest.key
        } label: {
            PullRequestRow(
                pullRequest: pullRequest, closedState: pullRequest.state, reason: reasons[pullRequest.id],
                showsLineCounts: !isListPane
            )
        }
        .tint(.primary)
        .contextMenu { LinkActions(url: pullRequest.url, title: pullRequest.title) }
        // The open pull request's row stays highlighted while the pull request is on screen.
        .cardRowFill(open == pullRequest.key ? Theme.openRowFill : nil)
    }
}

extension View {
    /// Draws `fill` over the card's own color behind a row of an inset grouped list. A translucent
    /// `listRowBackground` alone would show the list's background through the card.
    func cardRowFill(_ fill: Color?) -> some View {
        listRowBackground(fill.map { Color(.secondarySystemGroupedBackground).overlay($0) })
    }
}

extension AccountLists {
    /// True once the account has pull requests to list. The first load fills the list in
    /// batches, so the list has rows before the load ends.
    fileprivate var hasRows: Bool { hasLoaded || !openPullRequests.isEmpty }
}

/// The overlay on a list of the account's pull requests or repositories. It shows a spinner
/// until the first load returns rows, the error when that load fails, and `empty` when the
/// list is empty.
struct LoadState<Empty: View>: View {
    let store: GitHubStore
    let login: String
    let isEmpty: Bool
    @ViewBuilder var empty: Empty

    var body: some View {
        let lists = store.lists(of: login)
        if lists.hasRows {
            if isEmpty { empty }
        } else if let error = lists.listError {
            ContentUnavailableView {
                Label("Couldn't Load from GitHub", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { Task { await store.refresh(login, everything: true) } }
            }
        } else {
            ProgressView("Loading…")
        }
    }
}

/// A list row that reports a failed refresh. The rows under it show what loaded before.
struct RefreshError: View {
    let store: GitHubStore
    let login: String

    var body: some View {
        let lists = store.lists(of: login)
        if lists.hasRows, let error = lists.listError {
            Label(error, systemImage: "exclamationmark.triangle")
                .font(Theme.Fonts.rowMeta)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }
}
#endif
