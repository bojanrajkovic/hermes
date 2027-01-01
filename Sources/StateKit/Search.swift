import Foundation
import GitHubKit

/// What the text in a search field asks for. The Mac's command palette and the iOS app's
/// Search tab both parse their text into a `SearchQuery`.
public enum SearchQuery: Equatable, Sendable {
    case empty
    /// `repo#123`, `owner/repo#123`, or `#123` (no repository named).
    case reference(repository: String?, number: Int)
    /// A pasted github.com or hermes:// link.
    case link(DeepLink)
    case text(String)

    public init(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            self = .empty
        } else if trimmed.contains("://"), let url = URL(string: trimmed), let link = DeepLink(url: url) {
            self = .link(link)
        } else if let match = trimmed.wholeMatch(of: /([A-Za-z0-9_.\-]+(?:\/[A-Za-z0-9_.\-]+)?)?\s*#(\d+)/), let number = Int(match.2) {
            self = .reference(repository: match.1.map(String.init), number: number)
        } else {
            self = .text(trimmed)
        }
    }
}

/// Returns the query that the iOS app's Search tab sends to GitHub when the user types `text`.
///
/// The search covers the account `owner`, unless `text` already has a qualifier that selects an
/// account or a repository: `repo:`, `org:`, `user:`, or `owner:`. A negated qualifier, such as `-repo:`, only
/// leaves repositories out, so the search still covers the account.
public func gitHubSearchText(for text: String, in owner: String) -> String {
    // GitHub accepts `user:` for an organization too.
    withoutQuotes(text).contains(/(?:^|[\s(])(?:repo|org|user|owner):/.ignoresCase()) ? text : "\(text) user:\(owner)"
}

/// Removes each quoted phrase from `text`. GitHub treats everything inside quotes as words to search for,
/// even text such as `repo:`.
private func withoutQuotes(_ text: String) -> String {
    text.replacing(/"[^"]*"/, with: "")
}

/// Removes these rows from `found`, the results of GitHub's search:
///
/// - pull requests and issues that the iOS app's Search tab already lists, and duplicates of items from an earlier page
/// - ignored repositories and their items, unless the user's `text` has a `repo:` qualifier
///
/// - Parameter listed: The loaded pull requests and issues, which the tab shows above GitHub's results.
public func unlistedResults(
    of found: GitHubSearchResults, for text: String, listed: [SearchResult], ignoring ignored: Set<RepositoryRef>
) -> GitHubSearchResults {
    let ignored = withoutQuotes(text).contains(/(?:^|[\s(])repo:/.ignoresCase()) ? [] : ignored
    var seen = Set(listed.map(\.key))
    var results = found
    results.items.hits = found.items.hits.filter { !ignored.contains($0.key.repository) && seen.insert($0.key).inserted }
    results.repositories = found.repositories.filter { !ignored.contains($0.ref) }
    return results
}

/// Scores how well `query` matches `candidate`, ignoring case. Every word of
/// the query must appear in the candidate as a subsequence.
///
/// Matches at the start of a word and runs of consecutive letters score
/// higher, and a shorter candidate wins a tie, so "air" ranks "airway" above
/// "repair-scripts".
///
/// - Returns: Nil when the query does not match. Higher is better.
public func fuzzyScore(_ query: String, in candidate: String) -> Int? {
    let text = Array(candidate.lowercased())
    var total = 0
    for word in query.lowercased().split(separator: " ") {
        guard let score = bestSubsequenceScore(Array(word), in: text) else { return nil }
        total += score
    }
    return total * 100 - text.count
}

/// The best score over every position the word's first letter matches at,
/// taking the earliest match for each later letter.
private func bestSubsequenceScore(_ word: [Character], in text: [Character]) -> Int? {
    var best: Int?
    for start in text.indices where text[start] == word[0] {
        var score = 0
        var next = 0
        var previous = -2
        for index in start..<text.count where next < word.count && text[index] == word[next] {
            score += 1
            if index == previous + 1 { score += 5 }
            if index == 0 || !(text[index - 1].isLetter || text[index - 1].isNumber) { score += 8 }
            previous = index
            next += 1
        }
        if next == word.count { best = max(best ?? 0, score) }
    }
    return best
}

/// Returns the repositories that the name in a reference such as `air#12` can mean, best
/// match first. For `owner/repo`, the result is that one repository, whether or not
/// `repositories` contains it. For a bare name, the result is the five repositories in
/// `repositories` whose names `fuzzyScore` ranks highest.
public func referencedRepositories(_ name: String, among repositories: [RepositoryRef]) -> [RepositoryRef] {
    let parts = name.split(separator: "/")
    if parts.count == 2 { return [RepositoryRef(owner: String(parts[0]), name: String(parts[1]))] }
    return repositories
        .compactMap { repository in fuzzyScore(name, in: repository.name).map { (score: $0, repository: repository) } }
        .sorted { $0.score > $1.score }
        .prefix(5)
        .map(\.repository)
}

/// One row of the iOS app's search results.
public enum SearchResult: Hashable, Identifiable, Sendable {
    case pullRequest(PullRequest)
    case issue(Issue, in: RepositoryRef)
    /// A pull request or issue that the app hasn't loaded. Opening it loads it from GitHub.
    case unloaded(ItemKey)

    public var key: ItemKey {
        switch self {
        case .pullRequest(let pullRequest): pullRequest.key
        case .issue(let issue, let repository): ItemKey(repository: repository, number: issue.number)
        case .unloaded(let key): key
        }
    }

    public var id: ItemKey { key }
}

extension GitHubStore {
    /// Searches what the store has loaded for the account `owner`: its open pull requests, and
    /// the issues of each of its repositories whose issue list has loaded. A bare repository
    /// name in a reference can mean any of the account's repositories.
    /// - Parameter ignored: Repositories to leave out. A reference that includes the owner, such as
    ///   `owner/repo#123`, still finds an item in an ignored repository.
    public func search(_ query: SearchQuery, in owner: String, ignoring ignored: Set<RepositoryRef> = []) -> [SearchResult] {
        let pullRequests = openPullRequests(of: owner).filter { !ignored.contains($0.repository) }
        // The account's repository list omits a repository that the viewer can't push to, so the loop
        // adds the repository of each open pull request.
        var repositories = lists(of: owner).repositories.filter { !ignored.contains($0) }
        var seen = Set(repositories)
        for pullRequest in pullRequests where seen.insert(pullRequest.repository).inserted {
            repositories.append(pullRequest.repository)
        }
        // Sorts the repositories by name, so that titles with the same score keep their order from one search to the next.
        let issues = issueLists.keys.filter { $0.owner == owner && !ignored.contains($0) }.sorted { $0.name < $1.name }
            .flatMap { repository in listedIssues(of: repository).map { (repository: repository, issue: $0) } }
        return searchResults(for: query, pullRequests: pullRequests, issues: issues, repositories: repositories)
    }
}

/// Returns the rows that the iOS app's Search tab lists for `query`, best first.
///
/// - Text finds the pull requests and issues whose titles match it, in the order that `fuzzyScore` ranks them.
/// - `repo#123` finds that number in each repository that `referencedRepositories` returns.
///   A number that isn't loaded becomes an `unloaded` row.
/// - `#123` finds every loaded pull request and issue with that number.
/// - An empty query and a link return an empty array. The Search tab shows its own row for a link.
///
/// - Parameters:
///   - pullRequests: The loaded pull requests.
///   - issues: The loaded issues, each with its repository.
///   - repositories: The repositories that a bare name in a reference can mean.
public func searchResults(
    for query: SearchQuery, pullRequests: [PullRequest], issues: [(repository: RepositoryRef, issue: Issue)],
    repositories: [RepositoryRef]
) -> [SearchResult] {
    let loaded = pullRequests.map { (title: $0.title, result: SearchResult.pullRequest($0)) }
        + issues.map { (title: $0.issue.title, result: SearchResult.issue($0.issue, in: $0.repository)) }
    switch query {
    case .empty, .link:
        return []
    case .reference(nil, let number):
        return loaded.map(\.result).filter { $0.key.number == number }
    case .reference(let name?, let number):
        return referencedRepositories(name, among: repositories).map { repository in
            let key = ItemKey(repository: repository, number: number)
            return loaded.first { $0.result.key == key }?.result ?? .unloaded(key)
        }
    case .text(let text):
        // The sort is stable, so titles with the same score keep the order of `loaded`, which has the pull requests first.
        return loaded
            .compactMap { item in fuzzyScore(text, in: item.title).map { (score: $0, result: item.result) } }
            .sorted { $0.score > $1.score }
            .map(\.result)
    }
}
