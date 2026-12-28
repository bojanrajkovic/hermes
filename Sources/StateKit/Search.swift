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
