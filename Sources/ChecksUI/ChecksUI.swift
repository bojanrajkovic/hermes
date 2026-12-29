import GitHubKit
import HermesUI
import StateKit
import SwiftUI

#if os(macOS)
/// The CI checks of one commit: a list of checks grouped by workflow, and the
/// selected check's log, steps, or summary beside it.
///
/// The store reloads the list every ten seconds while a check is queued or running, a
/// workflow run waits for approval, or a required check is missing, and for the first two
/// minutes while the commit has no checks yet.
public struct ChecksScreen: View {
    private let commit: CommitKey
    private let requiredChecks: [String]
    private let store: GitHubStore
    private let initiallySelected: Check.ID?

    @State private var model = ChecksModel()

    /// - Parameters:
    ///   - requiredChecks: The names of the checks that merging requires. A required check that
    ///     nothing reported on the commit shows as "Not reported".
    ///   - initiallySelected: The check to show first, such as the one clicked in a
    ///     ``ChecksSummary``. Passing a different check later selects it. With `nil`, the first
    ///     failed check is selected.
    public init(
        repository: RepositoryRef, commitOID: String, requiredChecks: [String], store: GitHubStore,
        initiallySelected: Check.ID? = nil
    ) {
        commit = CommitKey(repository: repository, oid: commitOID)
        self.requiredChecks = requiredChecks
        self.store = store
        self.initiallySelected = initiallySelected
    }

    public var body: some View {
        let state = store.checks[commit]
        let checks = state?.shown(requiring: requiredChecks) ?? []
        HSplitView {
            ChecksLoadingView(state: state, isEmpty: checks.isEmpty, retry: reload) {
                CheckListView(groups: CheckList.grouped(checks), selection: $model.selection, rerun: rerun)
            }
            // Under every state, so the list can be refreshed when it is empty or failed to load.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                CheckListFooter(
                    rollup: state?.isLoaded == true ? CheckList.rollup(checks) : "", refreshError: state?.refreshError,
                    rerunFailed: rerunFailed(checks), isRerunning: model.isRerunning, refresh: reload
                )
            }
            // This inset is outside the loading view, so the rows show even when the commit has no checks.
            .safeAreaInset(edge: .top, spacing: 0) {
                if let state, state.hasRunsWithoutJobs {
                    RunsWithoutJobs(state: state, commit: commit, store: store)
                        .padding(.horizontal, Metrics.barHorizontalPadding)
                        .padding(.vertical, Metrics.barVerticalPadding)
                        .background(.bar)
                        .overlay(alignment: .bottom) { Divider() }
                }
            }
            .frame(minWidth: Metrics.listMinWidth, idealWidth: Metrics.listIdealWidth, maxWidth: Metrics.listMaxWidth)

            Group {
                if let check = model.selectedCheck(in: checks) {
                    CheckDetailView(check: check, repository: commit.repository, client: store.client) {
                        CheckDetailHeader(
                            check: check, isRerunning: model.isRerunning,
                            rerun: check.jobID.flatMap { id in check.canRerun ? { rerun(.job(id)) } : nil }
                        )
                    }
                } else {
                    ContentUnavailableView(
                        "No Check Selected", systemImage: "checklist",
                        description: Text("Select a check to see its log.")
                    )
                }
            }
            .frame(minWidth: Metrics.detailMinWidth, maxWidth: .infinity, maxHeight: .infinity)
        }
        .showing(.checks(commit), in: store)
        // A new commit starts from the check asked for, or from the first failed one.
        .onChange(of: commit.oid, initial: true) { model.selection = initiallySelected }
        .onChange(of: checks, initial: true) {
            if model.selectedCheck(in: checks) == nil { model.selection = CheckList.defaultSelection(checks) }
        }
        .onChange(of: initiallySelected) { _, selected in
            if let selected { model.selection = selected }
        }
        .rerunAlert(model)
    }

    private func reload() {
        Task { await store.loadChecks(commit) }
    }

    /// Runs the failed jobs of every workflow run again. `nil` when no job can run again.
    private func rerunFailed(_ checks: [Check]) -> (() -> Void)? {
        let runs = CheckList.rerunnableRuns(checks)
        return runs.isEmpty ? nil : { rerun(.failedJobs(runs: runs)) }
    }

    private func rerun(_ request: ChecksModel.Rerun) {
        Task { await model.rerun(request, on: commit, in: store) }
    }
}

/// A compact list of a commit's checks for an overview page: a one-line
/// rollup, then one line per check with failed checks first. It does not
/// scroll. Calls `onSelect` when a check is clicked, so the host can switch to
/// a ``ChecksScreen`` created with that check as `initiallySelected`.
public struct ChecksSummary: View {
    private let commit: CommitKey
    private let requiredChecks: [String]
    private let store: GitHubStore
    private let onSelect: (Check) -> Void

    /// - Parameter requiredChecks: The names of the checks that merging requires, as in ``ChecksScreen``.
    public init(
        repository: RepositoryRef, commitOID: String, requiredChecks: [String], store: GitHubStore,
        onSelect: @escaping (Check) -> Void
    ) {
        commit = CommitKey(repository: repository, oid: commitOID)
        self.requiredChecks = requiredChecks
        self.store = store
        self.onSelect = onSelect
    }

    public var body: some View {
        let state = store.checks[commit]
        let checks = state?.shown(requiring: requiredChecks) ?? []
        VStack(alignment: .leading, spacing: 2) {
            if let state, state.hasRunsWithoutJobs {
                RunsWithoutJobs(state: state, commit: commit, store: store).padding(.bottom, 2)
            }
            ChecksLoadingView(
                state: state, isEmpty: checks.isEmpty, isCompact: true, retry: { Task { await store.loadChecks(commit) } }
            ) {
                CheckSummaryList(checks: checks, onSelect: onSelect)
            }
            if let refreshError = state?.refreshError {
                RefreshErrorLabel(message: refreshError)
                    .font(Theme.Fonts.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .showing(.checks(commit), in: store)
    }
}

/// Lists the commit's workflow runs that have no jobs. Runs that GitHub could not start come
/// first, then runs that wait for approval.
private struct RunsWithoutJobs: View {
    let state: CommitChecks
    let commit: CommitKey
    let store: GitHubStore

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.barVerticalPadding) {
            ForEach(state.failedToStart, id: \.runID) { FailedToStartRow(run: $0, repository: commit.repository) }
            if !state.awaitingApproval.isEmpty {
                AwaitingApprovalRow(runs: state.awaitingApproval) {
                    try await approve(state.awaitingApproval, on: commit, in: store)
                }
            }
        }
    }
}
#endif

extension View {
    /// Shows an alert with the model's `rerunError` when a re-run request fails.
    func rerunAlert(_ model: ChecksModel) -> some View {
        alert(
            "Couldn't Re-run the Jobs",
            isPresented: Binding { model.rerunError != nil } set: { if !$0 { model.rerunError = nil } }
        ) {
            Button("OK") { model.rerunError = nil }
        } message: {
            Text(model.rerunError ?? "")
        }
    }
}

extension CommitChecks {
    var hasRunsWithoutJobs: Bool { !awaitingApproval.isEmpty || !failedToStart.isEmpty }

    /// Returns the commit's reported checks, then a check for each required name that nothing
    /// reported. Returns an empty list before the first load, because every required check would
    /// look missing.
    func shown(requiring required: [String]) -> [Check] {
        isLoaded ? checks + Check.missing(required: required, from: checks) : []
    }
}

#if os(macOS)
/// Approves workflow runs that wait for a maintainer, then reloads the commit's checks so the
/// runs' jobs show. The reload runs after a refusal too, so the list shows what still waits.
///
/// - Throws: The first refusal, unless the reload finds no run still waiting. GitHub can
///   approve a commit's other waiting runs along with the first, and then refuses the rest.
@MainActor
private func approve(_ runs: [CheckRun.Workflow], on commit: CommitKey, in store: GitHubStore) async throws {
    var refusal: (any Error)?
    for run in runs {
        do {
            try await store.client.approveWorkflowRun(repository: commit.repository, runID: run.runID)
        } catch {
            refusal = refusal ?? error
        }
    }

    // GitHub queues the jobs a moment after it answers.
    try? await Task.sleep(for: ChecksModel.rerunSettle)
    await store.loadChecks(commit)
    if let refusal, store.checks[commit]?.awaitingApproval.isEmpty != true { throw refusal }
}
#endif

/// Shows `content` once the checks have loaded and there are some; otherwise
/// a loading, error, or empty state.
struct ChecksLoadingView<Content: View>: View {
    let state: CommitChecks?
    /// True when the commit has neither reported checks nor missing required checks.
    let isEmpty: Bool
    var isCompact = false
    let retry: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        if let message = state?.errorMessage {
            if isCompact {
                HStack(spacing: Metrics.rowSpacing) {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Button("Retry", action: retry).controlSize(.small)
                }
                .font(Theme.Fonts.meta)
            } else {
                ContentUnavailableView {
                    Label("Couldn't Load Checks", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Retry", action: retry)
                }
            }
        } else if state?.isLoaded != true {
            if isCompact {
                HStack(spacing: Metrics.rowSpacing) {
                    ProgressView().controlSize(.small)
                    Text("Loading checks…").font(Theme.Fonts.meta).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Loading checks…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if isEmpty {
            if state?.hasRunsWithoutJobs == true {
                // The rows above show why the list is empty. The full screen
                // still fills its pane, so the rows and footer stay at its edges.
                if !isCompact { Color.clear }
            } else if isCompact {
                Label("No checks ran on this commit", systemImage: "checklist")
                    .font(Theme.Fonts.meta)
                    .foregroundStyle(.secondary)
            } else {
                ContentUnavailableView(
                    "No Checks", systemImage: "checklist",
                    description: Text("Nothing has reported a check on this commit.")
                )
            }
        } else {
            content
        }
    }
}
