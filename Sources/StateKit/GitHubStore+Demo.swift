#if DEBUG
import Foundation
import GitHubKit

extension GitHubStore {
    /// Fills an account's lists with invented records, as the account's first load would. A debug
    /// build of the iOS app shows them in its demo mode, where nothing loads from GitHub.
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
