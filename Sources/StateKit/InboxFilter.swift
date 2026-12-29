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

    /// The filter's title in the iOS navigation bar. The bar has less room than a sidebar row.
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

    /// Returns the pull requests under this filter, grouped by repository.
    ///
    /// `needsAttention` ranks the pull requests by reason, and the repository with the
    /// highest-ranked pull request comes first. The filter places a stack at the rank of its
    /// highest-ranked member and includes every member in `pullRequests`, so a member can be listed
    /// without a reason. Every other filter keeps the order of `repositories` and of `pullRequests`,
    /// and includes only the stack members that match.
    ///
    /// - Parameters:
    ///   - pullRequests: The account's open pull requests.
    ///   - repositories: The account's repositories.
    public func list(
        _ pullRequests: [PullRequest], repositories: [Repository], viewer: String, attention: AttentionSignals, now: Date,
        showingAllBots: Bool
    ) -> InboxList {
        // `repositorySections` needs every pull request, because it counts the bot pull requests that it hides.
        if self == .all {
            return InboxList(
                sections: repositorySections(
                    repositories: repositories, pullRequests: pullRequests, showingAllBots: showingAllBots, includingEmpty: false
                ),
                reasons: [:]
            )
        }

        let matching = pullRequests.filter {
            matches($0, viewer: viewer, attention: attention, now: now, showingAllBots: showingAllBots)
        }
        // `matches` has already left out the hidden bot pull requests, so `showingAllBots: true` keeps every
        // pull request in `listed`.
        func sections(_ listed: [PullRequest]) -> [RepositorySection] {
            repositorySections(repositories: repositories, pullRequests: listed, showingAllBots: true, includingEmpty: false)
        }
        guard self == .needsAttention else { return InboxList(sections: sections(matching), reasons: [:]) }

        let ranked = attentionList(matching, viewer: viewer, signals: attention, now: now)
        let stacks = Dictionary(grouping: pullRequests) { $0.stack?.stackID }
        var listed: Set<String> = []
        let withStacks = ranked
            .flatMap { [$0.pullRequest] + ($0.pullRequest.stack.flatMap { stacks[$0.stackID] } ?? []) }
            .filter { listed.insert($0.id).inserted }
        let firstRow = Dictionary(withStacks.enumerated().map { ($1.repository, $0) }, uniquingKeysWith: min)
        return InboxList(
            sections: sections(withStacks).sorted { firstRow[$0.ref]! < firstRow[$1.ref]! },
            reasons: Dictionary(ranked.map { ($0.pullRequest.id, $0.reason) }, uniquingKeysWith: { first, _ in first })
        )
    }
}

/// The pull requests under one `InboxFilter`, grouped by repository.
public struct InboxList: Sendable {
    /// The repositories in list order. Under `all`, a repository has a section even when all
    /// its pull requests are hidden bot pull requests, so the list can show a button that reveals them.
    public let sections: [RepositorySection]
    /// The reason each pull request needs the viewer's attention, by node ID. It's empty for
    /// every filter except `needsAttention`.
    public let reasons: [String: AttentionReason]

    /// The pull requests of every section, top row first.
    public var pullRequests: [PullRequest] { sections.flatMap(\.pullRequests) }

    /// Returns how many of the section's pull requests match the filter. The count leaves out the
    /// stack members that `needsAttention` lists without a reason.
    public func matchCount(in section: RepositorySection) -> Int {
        reasons.isEmpty ? section.shownPullRequestCount : section.pullRequests.count { reasons[$0.id] != nil }
    }
}
