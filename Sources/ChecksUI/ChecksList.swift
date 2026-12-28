#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The CI checks of one commit, grouped by workflow, with each check's state and how long it
/// took. A check's row opens the check's page on GitHub.
///
/// The store reloads the list while the view is on screen, as it does for the Mac's `ChecksScreen`.
public struct ChecksList: View {
    private let commit: CommitKey
    private let requiredChecks: [String]
    private let store: GitHubStore
    @Environment(\.openURL) private var openURL
    @Environment(\.isDemo) private var isDemo

    /// - Parameter requiredChecks: The names of the checks that merging requires. The list shows a
    ///   required check as "Not reported" when no app reported it on the commit.
    public init(repository: RepositoryRef, commitOID: String, requiredChecks: [String], store: GitHubStore) {
        commit = CommitKey(repository: repository, oid: commitOID)
        self.requiredChecks = requiredChecks
        self.store = store
    }

    public var body: some View {
        let state = store.checks[commit]
        let checks = state?.shown(requiring: requiredChecks) ?? []
        List {
            if let state {
                if let refreshError = state.refreshError {
                    RefreshErrorLabel(message: refreshError)
                        .font(Theme.Fonts.meta)
                        .foregroundStyle(.secondary)
                }
                ForEach(state.failedToStart, id: \.runID) { FailedToStartRow(run: $0, repository: commit.repository) }
                if !state.awaitingApproval.isEmpty {
                    LabeledContent("Waiting for approval", value: state.awaitingApproval.map(\.name).joined(separator: ", "))
                }
            }
            ForEach(CheckList.grouped(checks)) { group in
                Section(group.title) {
                    ForEach(group.checks) { check in
                        if let url = check.url {
                            Button { openURL(url) } label: { CheckRow(check: check) }
                                .tint(.primary)
                                .accessibilityHint("Opens the check on GitHub")
                        } else {
                            CheckRow(check: check)
                        }
                    }
                }
            }
        }
        .overlay {
            ChecksLoadingView(state: state, isEmpty: checks.isEmpty, retry: { Task { await store.loadChecks(commit) } }) {
                EmptyView()
            }
        }
        .refreshable {
            if isDemo { return }
            // The reload runs in its own task, so it finishes even if SwiftUI cancels the `refreshable` task.
            await Task { await store.loadChecks(commit) }.value
        }
        .showing(.checks(commit), in: store)
        .navigationTitle("Checks")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A one-line count of a commit's checks by state, such as "7 passed, 1 failed". The row
/// that opens a ``ChecksList`` shows it. While it is on screen, the store polls the commit's checks.
public struct ChecksCount: View {
    private let commit: CommitKey
    private let requiredChecks: [String]
    private let store: GitHubStore

    /// - Parameter requiredChecks: The names of the checks that merging requires, as in ``ChecksList``.
    public init(repository: RepositoryRef, commitOID: String, requiredChecks: [String], store: GitHubStore) {
        commit = CommitKey(repository: repository, oid: commitOID)
        self.requiredChecks = requiredChecks
        self.store = store
    }

    public var body: some View {
        let state = store.checks[commit]
        Group {
            if let state, state.isLoaded {
                Text(CheckList.rollup(state.shown(requiring: requiredChecks)))
            } else if state?.errorMessage != nil {
                Text("Couldn't load")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .showing(.checks(commit), in: store)
    }
}
#endif
