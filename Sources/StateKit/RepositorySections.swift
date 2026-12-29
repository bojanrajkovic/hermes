import GitHubKit

/// One repository's rows: its pull requests grouped into stacks, and its counts.
public struct RepositorySection: Identifiable, Hashable, Sendable {
    public let ref: RepositoryRef
    public let isPrivate: Bool
    /// The shown pull requests, with stacks folded into one group each.
    public let groups: [PullRequestGroup]
    public let shownPullRequestCount: Int
    /// Bot pull requests the bot filter leaves out.
    public let hiddenBotCount: Int
    public let openIssueCount: Int

    public var id: RepositoryRef { ref }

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

/// Builds the repository list: one section per repository that has an open
/// pull request or an open issue.
///
/// Repositories with pull requests in `pullRequests` come first, then the
/// rest, each part in the order of `repositories`. A pull request whose
/// repository is missing from `repositories` still gets a section.
///
/// - Parameter includingEmpty: Pass `false` to leave out repositories with no
///   pull request in `pullRequests`, for a filtered list.
public func repositorySections(
    repositories: [Repository], pullRequests: [PullRequest], showingAllBots: Bool, includingEmpty: Bool = true
) -> [RepositorySection] {
    let byRepository = Dictionary(grouping: pullRequests, by: \.repository)
    let known = Set(repositories.map(\.ref))
    var refs = repositories.map { (ref: $0.ref, isPrivate: $0.isPrivate, issues: $0.openIssueCount) }
    var seen = known
    for pullRequest in pullRequests where seen.insert(pullRequest.repository).inserted {
        refs.append((pullRequest.repository, false, 0))
    }

    let sections = refs.compactMap { repository -> RepositorySection? in
        let all = byRepository[repository.ref] ?? []
        let shown = all.filter { $0.isShown(showingAllBots: showingAllBots) }
        guard !all.isEmpty || (includingEmpty && repository.issues > 0) else { return nil }
        return RepositorySection(
            ref: repository.ref, isPrivate: repository.isPrivate, groups: PullRequest.grouped(shown),
            shownPullRequestCount: shown.count, hiddenBotCount: all.count - shown.count,
            openIssueCount: repository.issues
        )
    }
    return sections.filter { $0.shownPullRequestCount > 0 } + sections.filter { $0.shownPullRequestCount == 0 }
}
