#if DEBUG
import Foundation
import GitHubKit

extension GitHubStore {
    /// Fills an account's lists with `pullRequests` and `repositories` and marks the account as
    /// loaded, in place of the first load from GitHub. A debug build of the iOS app calls this in
    /// demo mode, with invented records.
    ///
    /// - Parameters:
    ///   - pullRequests: The account's open pull requests, in list order.
    ///   - mentions: Node IDs of the pull requests that mention the viewer.
    public func fill(
        account login: String, pullRequests: [PullRequest], repositories: [Repository], mentions: Set<String>
    ) {
        for pullRequest in pullRequests { self.pullRequests[pullRequest.key] = pullRequest }
        for repository in repositories { store(repository, startedAt: .now) }

        var lists = AccountLists()
        lists.openPullRequests = pullRequests.map(\.key)
        lists.repositories = repositories.map(\.ref)
        lists.signals.mentions = mentions
        lists.hasLoaded = true
        accounts[login] = lists
    }

    /// Stores the invented detail, checks, and viewed files of one pull request, as the first
    /// poll of its page would.
    ///
    /// - Parameters:
    ///   - checks: The checks of the pull request's head commit.
    ///   - viewedPaths: The files that the viewer marked viewed.
    public func fill(_ pullRequest: PullRequest, detail: PullRequestDetail, checks: [Check], viewedPaths: Set<String>) {
        details[pullRequest.key] = detail
        self.checks[CommitKey(repository: pullRequest.repository, oid: pullRequest.headOID)] = CommitChecks(
            checks: checks, isLoaded: true
        )
        take(
            PullRequestRevision(headOID: pullRequest.headOID, updatedAt: pullRequest.updatedAt, viewedPaths: viewedPaths),
            for: pullRequest.key, startedAt: .now
        )
    }
}
#endif
