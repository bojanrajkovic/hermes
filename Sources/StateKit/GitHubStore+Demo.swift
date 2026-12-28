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
        lists.lastRefresh = .now
        accounts[login] = lists
    }

    /// Stores the invented detail, checks, viewed files, and merge readiness of one pull request,
    /// as the first poll of its page would.
    ///
    /// - Parameters:
    ///   - checks: The checks of the pull request's head commit.
    ///   - viewedPaths: The files that the viewer marked viewed.
    public func fill(
        _ pullRequest: PullRequest, detail: PullRequestDetail, checks: [Check], viewedPaths: Set<String>, readiness: MergeReadiness
    ) {
        details[pullRequest.key] = detail
        self.readiness[pullRequest.key] = readiness
        self.checks[CommitKey(repository: pullRequest.repository, oid: pullRequest.headOID)] = CommitChecks(
            checks: checks, isLoaded: true
        )
        take(
            PullRequestRevision(headOID: pullRequest.headOID, updatedAt: pullRequest.updatedAt, viewedPaths: viewedPaths),
            for: pullRequest.key, startedAt: .now
        )
    }

    /// Stores `issues` as the only page of `repository`'s issue list, with each issue's
    /// description and comments, so the issue list and the issue pages show them without a load.
    public func fill(issues: [(issue: Issue, detail: IssueDetail)], of repository: RepositoryRef) {
        var list = IssueList()
        list.hasNextPage = false
        for (issue, detail) in issues {
            let key = ItemKey(repository: repository, number: issue.number)
            self.issues[key] = issue
            issueDetails[key] = detail
            list.keys.append(key)
        }
        issueLists[repository] = list
    }

    /// Stores the invented members of a stack, bottom first, as `loadStack(of:)` stores them.
    /// The members can include a merged pull request, which the account's lists don't have.
    public func fill(stack stackID: String, members: [PullRequest]) {
        for member in members { pullRequests[member.key] = member }
        stacks[stackID] = members.map(\.key)
    }
}
#endif
