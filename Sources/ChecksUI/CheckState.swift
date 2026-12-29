import Foundation
import GitHubKit

/// What a check's glyph and status label show. Finer than `Check.Outcome`,
/// which folds cancelled and action-required checks into "failed".
enum CheckState: Sendable, Hashable, CaseIterable {
    /// Merging requires the check, and nothing has reported it.
    case expected
    case passed, failed, running, queued, skipped, cancelled, neutral, actionRequired

    init(_ check: Check) {
        switch check {
        case .run(let run): self.init(status: run.status, conclusion: run.conclusion)
        case .status(let status):
            switch status.state {
            case .success: self = .passed
            case .failure, .error: self = .failed
            case .pending: self = .queued
            case .expected: self = .expected
            }
        }
    }

    init(status: CheckRun.Status, conclusion: CheckRun.Conclusion?) {
        guard status == .completed, let conclusion else {
            self = status == .inProgress ? .running : .queued
            return
        }
        switch conclusion {
        case .success: self = .passed
        case .failure, .timedOut, .startupFailure: self = .failed
        case .cancelled: self = .cancelled
        case .skipped: self = .skipped
        case .neutral, .stale: self = .neutral
        case .actionRequired: self = .actionRequired
        }
    }

    var isPending: Bool { self == .running || self == .queued }

    var label: String {
        switch self {
        case .expected: "Not reported"
        case .passed: "Passed"
        case .failed: "Failed"
        case .running: "Running"
        case .queued: "Queued"
        case .skipped: "Skipped"
        case .cancelled: "Cancelled"
        case .neutral: "Neutral"
        case .actionRequired: "Action required"
        }
    }

    /// Each state has its own shape, so the glyph reads without its color.
    var symbol: String {
        switch self {
        case .expected: "questionmark.circle.fill"
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .running: "arrow.triangle.2.circlepath"
        case .queued: "clock"
        case .skipped: "slash.circle"
        case .cancelled: "stop.circle"
        case .neutral: "minus.circle"
        case .actionRequired: "exclamationmark.triangle.fill"
        }
    }

    /// Position in a list that puts what needs attention first.
    var attentionRank: Int {
        switch self {
        case .failed: 0
        case .expected: 1
        case .actionRequired: 2
        case .cancelled: 3
        case .running: 4
        case .queued: 5
        case .passed: 6
        case .neutral: 7
        case .skipped: 8
        }
    }
}

/// One section of the check list.
struct CheckGroup: Identifiable, Equatable {
    enum Kind: Hashable {
        /// Required checks that nothing has reported.
        case expected
        /// The checks of the workflow with this name.
        case workflow(String)
        /// Checks from other apps and legacy statuses.
        case other
    }

    let id: Kind
    var checks: [Check]

    var title: String {
        switch id {
        case .expected: "Required, not reported"
        case .workflow(let name): name
        case .other: "Other checks"
        }
    }
}

enum CheckList {
    /// Groups checks by workflow name, in order of first appearance. Required checks that
    /// nothing has reported come first, and the other checks without a workflow last.
    static func grouped(_ checks: [Check]) -> [CheckGroup] {
        var groups: [CheckGroup] = []
        var other: [Check] = []
        let expected = checks.filter { $0.state == .expected }
        if !expected.isEmpty { groups.append(CheckGroup(id: .expected, checks: expected)) }
        for check in checks where check.state != .expected {
            guard case .run(let run) = check, let workflow = run.workflow else {
                other.append(check)
                continue
            }
            if let index = groups.firstIndex(where: { $0.id == .workflow(workflow.name) }) {
                groups[index].checks.append(check)
            } else {
                groups.append(CheckGroup(id: .workflow(workflow.name), checks: [check]))
            }
        }
        if !other.isEmpty { groups.append(CheckGroup(id: .other, checks: other)) }
        return groups
    }

    /// Sorts failed checks first, then required checks that nothing has reported, then running checks, then the rest.
    /// Checks in the same state keep GitHub's order.
    static func attentionFirst(_ checks: [Check]) -> [Check] {
        checks.enumerated()
            .sorted { ($0.element.state.attentionRank, $0.offset) < ($1.element.state.attentionRank, $1.offset) }
            .map(\.element)
    }

    /// A one-line count by state, such as "7 passed, 1 failed".
    static func rollup(_ checks: [Check]) -> String {
        let counts = Dictionary(grouping: checks, by: \.state).mapValues(\.count)
        let order: [CheckState] = [.passed, .failed, .expected, .cancelled, .actionRequired, .running, .queued, .skipped, .neutral]
        let parts = order.compactMap { state in counts[state].map { "\($0) \(state.label.lowercased())" } }
        return parts.isEmpty ? "No checks" : parts.joined(separator: ", ")
    }

    /// The check to select when the list first loads: the first failed one, or the first.
    static func defaultSelection(_ checks: [Check]) -> Check.ID? {
        (checks.first { $0.state == .failed } ?? checks.first)?.id
    }

    /// A duration as "2m 10s". Under a second shows as "0s".
    static func duration(from start: Date, to end: Date) -> String {
        Duration.seconds(max(0, end.timeIntervalSince(start).rounded()))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
    }
}

extension Check {
    var state: CheckState { CheckState(self) }

    var run: CheckRun? {
        if case .run(let run) = self { run } else { nil }
    }

    /// The app that reported the check. A legacy status does not say.
    var appName: String? { run?.appName }

    /// What a legacy status says about itself.
    var statusDescription: String? {
        if case .status(let status) = self, status.description?.isEmpty == false { status.description } else { nil }
    }

    /// The time a finished check took. Nil for legacy statuses and checks that have not finished.
    var duration: String? {
        guard let run, let start = run.startedAt, let end = run.completedAt else { return nil }
        return CheckList.duration(from: start, to: end)
    }

    /// The Actions job behind the check, when there is one.
    var jobID: Int? { run?.workflow == nil ? nil : run?.databaseID }

    /// Whether GitHub can run the check again: an Actions job that failed or was cancelled.
    /// Other apps' checks and legacy statuses are run again by their own service.
    var canRerun: Bool { jobID != nil && [.failed, .cancelled].contains(state) }

    /// Whether the app may have a log, steps, or a summary to show for the check. This is false for a
    /// skipped job, which has no log, and for a legacy status, which is only a link. It's true for every
    /// check run of another app, because only a request to GitHub shows whether one has a summary.
    var mayHaveContent: Bool { jobID == nil ? run != nil : state != .skipped }

    /// The title of the button that opens `url`. A check from another app can link to that app's site
    /// instead of GitHub.
    var linkTitle: String { jobID == nil ? "Open Details" : "Open on GitHub" }
}

extension CheckList {
    /// Returns the current version of `check` from a reloaded list. GitHub assigns a new ID when a check
    /// runs again. If the old ID is missing, this looks for the new attempt by name, workflow, and app.
    /// If the list has neither, it returns `check` unchanged.
    static func current(_ check: Check, in checks: [Check]) -> Check {
        func isAttempt(_ other: Check) -> Bool {
            guard let run = check.run, let otherRun = other.run else { return false }
            return run.name == otherRun.name && run.workflow == otherRun.workflow && run.appName == otherRun.appName
        }
        return checks.first { $0.id == check.id } ?? checks.first(where: isAttempt) ?? check
    }

    /// The workflow runs that have a job to run again, each once, in list order.
    static func rerunnableRuns(_ checks: [Check]) -> [Int] {
        var seen = Set<Int>()
        return checks.compactMap { check in
            guard check.canRerun, let id = check.run?.workflow?.runID, seen.insert(id).inserted else { return nil }
            return id
        }
    }
}
