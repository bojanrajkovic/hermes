import Foundation
import GitHubKit

/// A state that a pull request is in, such as ready to merge.
public struct PullRequestState: Hashable, Codable, Sendable {
    public let key: ItemKey
    public let reason: StateReason

    /// The ID of the state's notification. A later notification about the same state replaces the earlier one.
    public var notificationID: String { "\(key)/\(reason.rawValue)" }

    public init(key: ItemKey, reason: StateReason) {
        self.key = key
        self.reason = reason
    }
}

/// The states of one owner's pull requests, compared with the states that the app saved last time.
public struct StateChanges: Equatable, Sendable {
    /// The states to notify about, by pull request.
    public let new: [PullRequestState]
    /// The states to save for the next comparison.
    public let current: Set<PullRequestState>

    /// Finds the states that became true since the last comparison.
    ///
    /// The app saves only what is true now, so a state that ends and comes back is new again.
    ///
    /// - Parameters:
    ///   - pullRequests: All of the owner's open pull requests.
    ///   - saved: The states from the last comparison. Nil for the first comparison, which only saves
    ///     the states. Otherwise, all of them would be new.
    ///   - reasons: The states that the user wants notifications about.
    public init(
        pullRequests: [PullRequest], viewer: String, signals: AttentionSignals,
        saved: Set<PullRequestState>?, reasons: Set<StateReason>, now: Date
    ) {
        var current = Set(pullRequests.flatMap { pullRequest in
            attentionReasons(for: pullRequest, viewer: viewer, signals: signals, now: now)
                .compactMap(StateReason.init).map { PullRequestState(key: pullRequest.key, reason: $0) }
        })
        // After a push to the base branch, GitHub needs some time to compute whether a pull request can merge.
        // Until then, the pull request keeps its saved states. Otherwise, the app would notify about "ready to
        // merge" again a moment later.
        let unknown = Set(pullRequests.filter { $0.mergeable == .unknown }.map(\.key))
        current.formUnion((saved ?? []).filter { unknown.contains($0.key) && $0.reason != .newCommits })

        self.current = current
        new = saved.map { current.subtracting($0) }?.filter { reasons.contains($0.reason) }
            .sorted { ("\($0.key)", $0.reason.rawValue) < ("\($1.key)", $1.reason.rawValue) } ?? []
    }
}

extension StateReason {
    /// Converts an Inbox reason to the matching state. Returns nil when that reason isn't a state that Hermes
    /// notifies about.
    init?(_ reason: AttentionReason) {
        switch reason {
        case .readyToMerge: self = .readyToMerge
        case .newCommits: self = .newCommits
        case .conflicts, .needsRebase: self = .conflicts
        case .reviewRequested, .changesRequested, .failingChecks, .teamReviewRequested, .mentioned, .openedRecently: return nil
        }
    }
}

extension NotificationText {
    /// Writes the notification that `pullRequest` is now in the state `reason`.
    public init(_ reason: StateReason, of pullRequest: PullRequest) {
        let body = switch reason {
        case .readyToMerge: "Ready to merge."
        case .newCommits: "New commits since your review."
        case .conflicts where pullRequest.mergeable == .conflicting: "Conflicts with \(pullRequest.baseRefName)."
        case .conflicts: "Needs a rebase, because \(pullRequest.baseRefName) was merged."
        }
        self.init(title: pullRequest.title, key: pullRequest.key, body: body, url: pullRequest.url)
    }
}
