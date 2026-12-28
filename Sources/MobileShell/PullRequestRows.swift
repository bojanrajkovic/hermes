#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The rows of a pull request list: single pull requests, and each stack as a header row with
/// its pull requests indented under it. A tap on a pull request's row opens it.
struct PullRequestRows: View {
    let groups: [PullRequestGroup]
    /// The pull request that the list's tab has open.
    @Binding var open: ItemKey?
    /// The attention inbox's reason for each pull request, by node ID.
    var reasons: [String: AttentionReason] = [:]
    /// Names each pull request's repository, for a list across repositories.
    var showsRepository = false
    @Environment(\.isListPane) private var isListPane

    var body: some View {
        ForEach(groups) { group in
            switch group {
            case .single(let pullRequest):
                row(pullRequest)
            case .stack(let stack):
                StackRow(stack: stack)
                    .listRowBackground(Color(.secondarySystemBackground))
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
                showsRepository: showsRepository, showsLineCounts: !isListPane
            )
        }
        .tint(.primary)
        // The open pull request's row stays highlighted while the pull request is on screen.
        .listRowBackground(open == pullRequest.key ? Color.accentColor.opacity(0.12) : nil)
    }
}

extension AccountLists {
    /// True once the account has pull requests to list. The first load fills the list in
    /// batches, so the list has rows before the load ends.
    fileprivate var hasRows: Bool { hasLoaded || !openPullRequests.isEmpty }
}

/// What covers a list of the account's pull requests or repositories: a spinner until the
/// first load brings rows, the error when that load fails, and `empty` when the list has no rows.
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
                Label("Couldn't Load Pull Requests", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { Task { await store.refresh(login, everything: true) } }
            }
        } else {
            ProgressView("Loading pull requests…")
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
