import Foundation
import GitHubKit

/// A cross-repository pull request filter.
public enum InboxFilter: String, CaseIterable, Identifiable, Sendable {
    case needsAttention, yours, failing, drafts, bots, all

    public var id: Self { self }

    public var title: String {
        switch self {
        case .needsAttention: "Needs Your Attention"
        case .yours: "Yours"
        case .failing: "Failing CI"
        case .drafts: "Drafts"
        case .bots: "Bots"
        case .all: "All Pull Requests"
        }
    }

    /// The title on a filter chip, which has less room than a sidebar row.
    public var shortTitle: String {
        switch self {
        case .needsAttention: "Needs You"
        case .yours: "Yours"
        case .failing: "Failing CI"
        case .drafts: "Drafts"
        case .bots: "Bots"
        case .all: "All"
        }
    }

    /// The message that the list shows when no pull request matches this filter.
    public var emptyDescription: String {
        switch self {
        case .needsAttention: "Nothing in this account needs you right now."
        case .yours: "You have no open pull requests in this account."
        case .failing: "No open pull request has failing checks."
        case .drafts: "There are no draft pull requests."
        case .bots: "No bot has an open pull request."
        case .all: "This account has no open pull requests."
        }
    }

    public var symbol: String {
        switch self {
        case .needsAttention: "bell"
        case .yours: "person"
        case .failing: "xmark.octagon"
        case .drafts: "pencil.line"
        case .bots: "gearshape.2"
        case .all: "tray.full"
        }
    }

    /// Whether `pullRequest` belongs under this filter.
    ///
    /// Every filter except `bots` leaves out the bot pull requests the bot
    /// filter hides. `bots` lists every bot pull request.
    ///
    /// - Parameters:
    ///   - viewer: The signed-in user's login.
    ///   - attention: The viewer's part in each pull request, for `needsAttention`.
    public func matches(
        _ pullRequest: PullRequest, viewer: String, attention: AttentionSignals, now: Date, showingAllBots: Bool
    ) -> Bool {
        if self == .bots { return pullRequest.author?.isBot == true }
        guard pullRequest.isShown(showingAllBots: showingAllBots) else { return false }

        switch self {
        case .needsAttention: return attentionReason(for: pullRequest, viewer: viewer, signals: attention, now: now) != nil
        case .yours: return pullRequest.author?.login == viewer
        case .failing: return pullRequest.checkState?.isFailing == true
        case .drafts: return pullRequest.isDraft
        case .bots, .all: return true
        }
    }

    /// Returns the pull requests under this filter as the rows of a list.
    ///
    /// `needsAttention` ranks the pull requests by reason. It places a stack at the rank of its
    /// most urgent member and includes every member in `pullRequests`, so a member can be listed
    /// without a reason. Every other filter keeps the order of `pullRequests` and includes only
    /// the stack members that match.
    ///
    /// - Parameter pullRequests: The account's open pull requests.
    public func list(
        _ pullRequests: [PullRequest], viewer: String, attention: AttentionSignals, now: Date, showingAllBots: Bool
    ) -> InboxList {
        let matching = pullRequests.filter {
            matches($0, viewer: viewer, attention: attention, now: now, showingAllBots: showingAllBots)
        }
        guard self == .needsAttention else { return InboxList(groups: PullRequest.grouped(matching), reasons: [:]) }

        let ranked = attentionList(matching, viewer: viewer, signals: attention, now: now)
        let stacks = Dictionary(grouping: pullRequests) { $0.stack?.stackID }
        var listed: Set<String> = []
        let withStacks = ranked
            .flatMap { [$0.pullRequest] + ($0.pullRequest.stack.flatMap { stacks[$0.stackID] } ?? []) }
            .filter { listed.insert($0.id).inserted }
        return InboxList(
            groups: PullRequest.grouped(withStacks),
            reasons: Dictionary(ranked.map { ($0.pullRequest.id, $0.reason) }, uniquingKeysWith: { first, _ in first })
        )
    }
}

/// The rows of a list of pull requests under one `InboxFilter`.
public struct InboxList: Sendable {
    /// The pull requests in list order, with each stack as one group.
    public let groups: [PullRequestGroup]
    /// The reason each pull request needs the viewer's attention, by node ID. It's empty for
    /// every filter except `needsAttention`.
    public let reasons: [String: AttentionReason]

    /// The pull requests of every group, top row first.
    public var pullRequests: [PullRequest] {
        groups.flatMap { group in
            switch group {
            case .single(let pullRequest): [pullRequest]
            case .stack(let stack): stack.pullRequests
            }
        }
    }
}
