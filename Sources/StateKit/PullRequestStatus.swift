import GitHubKit

/// What the status line on the iOS pull request page says.
public enum PullRequestStatus: Hashable, Sendable {
    /// Open, and at least one thing blocks the merge. The first blocker is the strongest.
    case blocked(MergeBlocker, others: [MergeBlocker])
    /// Open, and nothing blocks the merge.
    case ready
    case merged
    /// Closed without merging.
    case closed
}

/// A condition that stops an open pull request from merging.
public enum MergeBlocker: Hashable, Sendable {
    case changesRequested
    /// Required checks failed. The count is nil until the commit's checks load.
    case checksFailing(count: Int?)
    /// A required check hasn't reported a status.
    case checkMissing
    case conflicts(base: String)
    /// The base branch belongs to a pull request that merged.
    case needsRebase
    /// The repository requires the branch to be up to date with its base, and it isn't.
    case behind(base: String)
    /// A required review is missing.
    case reviewRequired
    case checksRunning
    case draft
    /// GitHub blocks the merge for a reason that Hermes doesn't load, such as an unresolved conversation.
    case otherRequirement
    /// The viewer can't push to the repository, so GitHub won't let them merge.
    case noPermission
    /// GitHub hasn't said yet whether the pull request can merge.
    case undetermined

    /// How serious a blocker is. The status line colors each blocker by its kind.
    public enum Kind: Hashable, Sendable {
        /// Somebody has to fix something.
        case problem
        /// A review or a check has to finish.
        case waiting
        /// Any other blocker, such as a draft.
        case neutral
    }

    public var kind: Kind {
        switch self {
        case .changesRequested, .checksFailing, .conflicts, .needsRebase, .behind: .problem
        case .checkMissing, .reviewRequired, .checksRunning, .otherRequirement: .waiting
        case .draft, .noPermission, .undetermined: .neutral
        }
    }

    public var label: String {
        switch self {
        case .changesRequested: "Changes requested"
        case .checksFailing(nil): "Checks failing"
        case .checksFailing(1): "1 check failing"
        case .checksFailing(let count?): "\(count) checks failing"
        case .checkMissing: "Required check missing"
        case .conflicts(let base): "Conflicts with \(base)"
        case .needsRebase: "Needs rebase"
        case .behind(let base): "Behind \(base)"
        case .reviewRequired: "Waiting for a review"
        case .checksRunning: "Checks running"
        case .draft: "Draft"
        case .otherRequirement: "Merge requirements not met"
        case .noPermission: "You can't merge in this repository"
        case .undetermined: "Checking whether this can merge"
        }
    }
}

/// Returns what blocks `pullRequest` from merging, strongest first.
/// Blockers that match an `AttentionReason` are in that enum's order, so the page and the Inbox agree
/// on the strongest one. Running checks and the draft state come last, because `AttentionReason`
/// doesn't include them.
///
/// - Parameters:
///   - viewer: The signed-in user's login. A review requested from the viewer comes first, as in the Inbox.
///   - signals: The viewer's attention signals. The function reads only `mergedBranches`.
///   - readiness: What GitHub says about merging the pull request. Nil until it loads.
///   - checks: The checks of the head commit. Empty until they load.
public func pullRequestStatus(
    of pullRequest: PullRequest, viewer: String, signals: AttentionSignals, readiness: MergeReadiness?, checks: [Check]
) -> PullRequestStatus {
    switch pullRequest.state {
    case .merged: return .merged
    case .closed: return .closed
    case .open: break
    }

    let base = pullRequest.baseRefName
    var ranked: [(reason: AttentionReason, blocker: MergeBlocker)] = []
    switch pullRequest.reviewDecision {
    case .changesRequested: ranked.append((.changesRequested, .changesRequested))
    case .reviewRequired:
        let isViewerAsked = pullRequest.requestedReviewers.contains(.user(login: viewer))
        ranked.append((isViewerAsked ? .reviewRequested : .teamReviewRequested, .reviewRequired))
    case .approved, nil: break
    }
    switch pullRequest.checkState {
    case .failed:
        ranked.append((.failingChecks, .checksFailing(count: failingCount(checks, required: readiness?.requiredChecks ?? []))))
    case .missing: ranked.append((.failingChecks, .checkMissing))
    case .passed, .pending, .optionalFailed, nil: break
    }
    if pullRequest.mergeable == .conflicting || readiness?.state == .dirty { ranked.append((.conflicts, .conflicts(base: base))) }
    if signals.mergedBranches.contains(ItemBranch(repository: pullRequest.repository, name: base)) {
        ranked.append((.needsRebase, .needsRebase))
    } else if readiness?.state == .behind {
        ranked.append((.needsRebase, .behind(base: base)))
    }

    var blockers = ranked.sorted { $0.reason < $1.reason }.map(\.blocker)
    if pullRequest.checkState == .pending { blockers.append(.checksRunning) }
    if pullRequest.isDraft { blockers.append(.draft) }
    if let strongest = blockers.first { return .blocked(strongest, others: Array(blockers.dropFirst())) }

    switch readiness?.state {
    case .clean, .hasHooks, .unstable: return readiness?.viewerCanPush == false ? .blocked(.noPermission, others: []) : .ready
    case .blocked: return .blocked(.otherRequirement, others: [])
    // The code above already returned a blocker for `dirty` and `behind`. A `draft` state here means that
    // the readiness loaded before the pull request left draft.
    case .dirty, .behind, .draft, .unknown, nil: return .blocked(.undetermined, others: [])
    }
}

/// Returns the number of required checks that failed. If none of the failed checks is known to be
/// required, returns the number of all failed checks. Returns nil when `checks` doesn't include a failed check.
private func failingCount(_ checks: [Check], required: [String]) -> Int? {
    let failed = checks.filter { $0.outcome == .failed }
    let blocking = failed.filter { required.contains($0.name) }
    if !blocking.isEmpty { return blocking.count }
    return failed.isEmpty ? nil : failed.count
}
