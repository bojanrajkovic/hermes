#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The CI checks of one commit, grouped by workflow, with each check's state and how long it
/// took. Tapping a check pushes a page with its log, steps, or summary. If the app has nothing to show
/// for the check, the tap opens the check's link in the browser instead. A button at the end of the list
/// runs the failed jobs again.
///
/// The store reloads the list while the view is on screen, as it does for the Mac's `ChecksScreen`.
public struct ChecksList: View {
    private let commit: CommitKey
    private let requiredChecks: [String]
    private let store: GitHubStore
    @State private var opened: CheckPage.Target?
    @State private var model = ChecksModel()
    @Environment(\.openURL) private var openURL
    @Environment(\.isDemo) private var isDemo

    /// - Parameters:
    ///   - requiredChecks: The names of the checks that merging requires. The list shows a
    ///     required check as "Not reported" when no app reported it on the commit.
    ///   - initiallyOpened: The check whose page is open when the list first appears.
    public init(
        repository: RepositoryRef, commitOID: String, requiredChecks: [String], store: GitHubStore, initiallyOpened: Check? = nil
    ) {
        commit = CommitKey(repository: repository, oid: commitOID)
        self.requiredChecks = requiredChecks
        self.store = store
        _opened = State(initialValue: initiallyOpened.map { [commit] in CheckPage.Target(check: $0, commit: commit) })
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
                        if check.mayHaveContent {
                            row(check, symbol: "chevron.right") { opened = CheckPage.Target(check: check, commit: commit) }
                        } else if let url = check.url {
                            row(check, symbol: "arrow.up.forward") { openURL(url) }
                                .accessibilityHint("Opens in the browser")
                        } else {
                            CheckRow(check: check)
                        }
                    }
                }
            }
            let runs = CheckList.rerunnableRuns(checks)
            if !runs.isEmpty {
                RerunButton(title: "Re-run Failed Jobs") { await model.rerun(.failedJobs(runs: runs), on: commit, in: store) }
                    .labelStyle(.titleAndIcon)
                    .frame(maxWidth: .infinity)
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
        .rerunAlert(model)
        .navigationTitle("Checks")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { CheckPage(target: $0, store: store) }
    }

    /// Returns a check's row as a button. The trailing symbol shows whether a tap opens a page in the app
    /// or a link in the browser.
    private func row(_ check: Check, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.rowGlyphSpacing) {
                CheckRow(check: check)
                Image(systemName: symbol)
                    .font(Theme.Fonts.pageMeta.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .tint(.primary)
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
