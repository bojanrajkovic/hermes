import GitHubKit
import HermesUI
import SwiftUI

enum Metrics {
    static let listMinWidth: CGFloat = 220
    static let listIdealWidth: CGFloat = 280
    static let listMaxWidth: CGFloat = 420
    static let detailMinWidth: CGFloat = 360
    static let rowSpacing: CGFloat = 8
    static let rowVerticalPadding: CGFloat = 3
    static let glyphWidth: CGFloat = 18
    static let barHorizontalPadding: CGFloat = 12
    static let barVerticalPadding: CGFloat = 6
    /// Lines the summary's title up with the Markdown under it.
    static let summaryInset: CGFloat = 24
}

/// The status glyph of a check or step. The shape differs per state; the
/// color only reinforces it.
struct StatusGlyph: View {
    let state: CheckState
    @ScaledMetric private var width = Metrics.glyphWidth

    var body: some View {
        Image(systemName: state.symbol)
            .symbolEffect(.rotate, options: .repeat(.continuous), isActive: state == .running)
            .foregroundStyle(color)
            .frame(width: width)
            .accessibilityLabel(state.label)
            .help(state.label)
    }

    private var color: AnyShapeStyle {
        switch state {
        case .passed: AnyShapeStyle(.green)
        case .failed: AnyShapeStyle(.red)
        case .running, .actionRequired, .expected: AnyShapeStyle(.orange)
        case .queued, .skipped, .cancelled, .neutral: AnyShapeStyle(.secondary)
        }
    }
}

/// How long something took, or a ticking "running for 1m 4s" while it has not finished.
struct TimingText: View {
    let state: CheckState
    let startedAt: Date?
    let completedAt: Date?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if let startedAt, let completedAt {
                Text(CheckList.duration(from: startedAt, to: completedAt))
            } else if state == .running, let startedAt {
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    Text("running for \(CheckList.duration(from: startedAt, to: context.date))")
                }
            } else if state == .queued {
                Text("queued")
            }
        }
        .font(Theme.Fonts.meta.monospacedDigit())
        .foregroundStyle(.secondary)
        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: true)
    }
}

extension TimingText {
    init(check: Check) {
        self.init(state: check.state, startedAt: check.run?.startedAt, completedAt: check.run?.completedAt)
    }
}

#if os(macOS)
/// The checks grouped by workflow, with a selection.
struct CheckListView: View {
    let groups: [CheckGroup]
    @Binding var selection: Check.ID?
    let rerun: (ChecksModel.Rerun) -> Void

    var body: some View {
        List(selection: $selection) {
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.checks) { check in
                        CheckRow(check: check)
                            .tag(check.id)
                            .listRowSeparator(.hidden)
                            .contextMenu { CheckMenu(check: check, rerun: rerun) }
                    }
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .accessibilityLabel("Checks")
    }
}

/// The right-click menu of a check.
struct CheckMenu: View {
    let check: Check
    /// `nil` where the list cannot follow the rerun, such as the overview's summary.
    var rerun: ((ChecksModel.Rerun) -> Void)?
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let rerun, check.canRerun, let job = check.jobID, let workflow = check.run?.workflow {
            Button("Re-run Job") { rerun(.job(job)) }
            Button("Re-run Failed Jobs in \(workflow.name)") { rerun(.failedJobs(runs: [workflow.runID])) }
            Divider()
        }
        if let url = check.url {
            Button("Open on GitHub") { openURL(url) }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
    }
}
#endif

/// A check in the full list: glyph, name over the reporting app, and timing.
struct CheckRow: View {
    let check: Check

    var body: some View {
        StatusRow(state: check.state, name: check.name, detail: check.appName ?? check.statusDescription, timing: TimingText(check: check))
    }
}

/// Shows the glyph, name, optional detail, and duration of a check or a step. At accessibility text
/// sizes, the text wraps and the duration moves below it.
struct StatusRow: View {
    let state: CheckState
    let name: String
    var detail: String?
    let timing: TimingText
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: Metrics.rowSpacing) {
            StatusGlyph(state: state)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(Theme.Fonts.tableCell)
                if let detail {
                    Text(detail)
                        .font(Theme.Fonts.meta)
                        .foregroundStyle(.secondary)
                }
                if typeSize.isAccessibilitySize { timing }
            }
            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            .truncationMode(.tail)
            Spacer(minLength: Metrics.rowSpacing)
            if !typeSize.isAccessibilitySize { timing }
        }
        .padding(.vertical, Metrics.rowVerticalPadding)
        .accessibilityElement(children: .combine)
    }
}

#if os(macOS)
/// The bar under the list: the rollup and a refresh button. While the latest
/// refresh has failed, the reason replaces the rollup, which may be out of date.
struct CheckListFooter: View {
    let rollup: String
    var refreshError: String?
    /// Runs every failed job again. `nil` when none can run again.
    let rerunFailed: (() -> Void)?
    let isRerunning: Bool
    let refresh: () -> Void

    var body: some View {
        HStack {
            Group {
                if let refreshError {
                    RefreshErrorLabel(message: refreshError)
                } else {
                    Text(rollup)
                }
            }
            .font(Theme.Fonts.meta)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer()
            if let rerunFailed {
                Button("Re-run Failed", action: rerunFailed)
                    .controlSize(.small)
                    .disabled(isRerunning)
                    .help("Run the failed and cancelled jobs again")
            }
            Button(action: refresh) {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("r", modifiers: .command)
            .accessibilityLabel("Refresh checks")
            .help("Refresh checks (⌘R)")
        }
        .padding(.horizontal, Metrics.barHorizontalPadding)
        .padding(.vertical, Metrics.barVerticalPadding)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

/// Workflow runs that wait for a maintainer's approval, with a button that approves them.
/// GitHub doesn't list such runs among a commit's checks, so without this row a required
/// check they would report looks missing for no visible reason.
struct AwaitingApprovalRow: View {
    let runs: [CheckRun.Workflow]
    /// Approves every run in `runs` and reloads the checks.
    let approve: () async throws -> Void

    @State private var isApproving = false
    @State private var approveError: String?

    var body: some View {
        HStack(spacing: Metrics.rowSpacing) {
            StatusGlyph(state: .actionRequired)
            VStack(alignment: .leading, spacing: 1) {
                Text("Waiting for approval")
                    .font(Theme.Fonts.tableCell)
                    .lineLimit(1)
                Text(runs.map(\.name).joined(separator: ", "))
                    .font(Theme.Fonts.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Metrics.rowSpacing)
            Button("Approve") {
                Task {
                    isApproving = true
                    defer { isApproving = false }
                    do { try await approve() } catch { approveError = ChecksError.message(for: error) }
                }
            }
            .controlSize(.small)
            .disabled(isApproving)
            .help("Approve these workflow runs so they start")
        }
        .alert(
            "Couldn't Approve the Workflows",
            isPresented: Binding { approveError != nil } set: { if !$0 { approveError = nil } }
        ) {
            Button("OK") { approveError = nil }
        } message: {
            Text(approveError ?? "")
        }
    }
}
#endif

/// Shows a workflow run that GitHub could not start, with a button that opens the run's page,
/// where GitHub shows the reason.
struct FailedToStartRow: View {
    let run: CheckRun.Workflow
    let repository: RepositoryRef
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: Metrics.rowSpacing) {
            StatusGlyph(state: .failed)
            VStack(alignment: .leading, spacing: 1) {
                Text("Failed to start")
                    .font(Theme.Fonts.tableCell)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(run.name)
                    .font(Theme.Fonts.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: Metrics.rowSpacing)
            if let url = URL(string: "https://github.com/\(repository)/actions/runs/\(run.runID)") {
                Button("Open on GitHub") { openURL(url) }
                    .controlSize(.small)
                    .help(url.absoluteString)
            }
        }
    }
}

/// Why the latest refresh failed, next to checks that may be out of date.
struct RefreshErrorLabel: View {
    let message: String

    var body: some View {
        Label("Couldn't refresh. \(message)", systemImage: "exclamationmark.triangle")
            .help(message)
    }
}

#if os(macOS)
/// The compact list for an overview page: a rollup line, then one line per
/// check with failed checks first.
struct CheckSummaryList: View {
    let checks: [Check]
    let onSelect: (Check) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(CheckList.rollup(checks))
                .font(Theme.Fonts.meta)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .padding(.bottom, 2)
            ForEach(CheckList.attentionFirst(checks)) { check in
                CheckSummaryRow(check: check) { onSelect(check) }
            }
        }
    }
}

private struct CheckSummaryRow: View {
    let check: Check
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Metrics.rowSpacing) {
                StatusGlyph(state: check.state)
                Text(check.name)
                    .font(Theme.Fonts.tableCell)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: Metrics.rowSpacing)
                TimingText(check: check)
            }
            .padding(.vertical, Metrics.rowVerticalPadding)
            .padding(.horizontal, 4)
            .contentShape(.rect)
            .background(isHovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu { CheckMenu(check: check) }
        .accessibilityHint("Shows the check's details")
    }
}
#endif
