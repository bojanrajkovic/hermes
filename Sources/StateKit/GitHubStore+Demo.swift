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
}
#endif
