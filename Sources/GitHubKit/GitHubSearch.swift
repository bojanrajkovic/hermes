import Foundation

/// A pull request or issue that GitHub's search found. It has only the fields that a search row shows.
/// The query leaves out checks and review status, because GitHub spends about 100 ms on them for
/// each pull request.
public struct ItemHit: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        /// A pull request that isn't an open draft.
        case pullRequest(LinkedPullRequest.State)
        /// An open pull request that is a draft.
        case draftPullRequest
        case issue(Issue.State)
    }

    public let key: ItemKey
    public let kind: Kind
    public let title: String
    /// The author's login. Nil when the author's account was deleted.
    public let author: String?
    public let updatedAt: Date

    public var id: ItemKey { key }

    public init(key: ItemKey, kind: Kind, title: String, author: String?, updatedAt: Date) {
        self.key = key
        self.kind = kind
        self.title = title
        self.author = author
        self.updatedAt = updatedAt
    }
}

extension ItemHit: Decodable {
    fileprivate static let fields = """
        __typename
        ... on PullRequest { number title state isDraft updatedAt author { login } repository { name owner { login } } }
        ... on Issue { number title state updatedAt author { login } repository { name owner { login } } }
        """

    private enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case number, title, state, isDraft, updatedAt, author, repository
    }
    private struct Author: Decodable { let login: String }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if try container.decode(String.self, forKey: .typename) == "PullRequest" {
            let state = try container.decode(LinkedPullRequest.State.self, forKey: .state)
            let isDraft = try container.decode(Bool.self, forKey: .isDraft)
            // GitHub still returns `isDraft: true` for a closed draft. Its row shows the closed state.
            kind = state == .open && isDraft ? .draftPullRequest : .pullRequest(state)
        } else {
            kind = .issue(try container.decode(Issue.State.self, forKey: .state))
        }
        key = ItemKey(
            repository: try container.decode(RepositoryRef.self, forKey: .repository),
            number: try container.decode(Int.self, forKey: .number)
        )
        title = try container.decode(String.self, forKey: .title)
        author = try container.decodeIfPresent(Author.self, forKey: .author)?.login
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

/// A repository that GitHub's search found.
public struct RepositoryHit: Sendable, Hashable, Identifiable {
    public let ref: RepositoryRef
    public let isPrivate: Bool
    /// Nil when the repository has no description.
    public let description: String?

    public var id: RepositoryRef { ref }

    public init(ref: RepositoryRef, isPrivate: Bool, description: String?) {
        self.ref = ref
        self.isPrivate = isPrivate
        self.description = description
    }
}

extension RepositoryHit: Decodable {
    private enum CodingKeys: String, CodingKey { case isPrivate, description }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ref = try RepositoryRef(from: decoder)
        isPrivate = try container.decode(Bool.self, forKey: .isPrivate)
        description = try container.decodeIfPresent(String.self, forKey: .description)
    }
}

/// The pull requests and issues that have loaded so far for one search.
public struct ItemHits: Sendable, Equatable {
    public var hits: [ItemHit]
    /// How many pull requests and issues the search matches on GitHub.
    public let totalCount: Int
    /// Where the next page starts. Nil when every result has loaded.
    public let nextCursor: String?

    public init(hits: [ItemHit], totalCount: Int, nextCursor: String?) {
        self.hits = hits
        self.totalCount = totalCount
        self.nextCursor = nextCursor
    }
}

extension ItemHits: Decodable {
    fileprivate static let fields = "issueCount pageInfo { hasNextPage endCursor } nodes { \(ItemHit.fields) }"

    private enum CodingKeys: String, CodingKey { case issueCount }

    public init(from decoder: any Decoder) throws {
        let page = try Connection<ItemHit>(from: decoder)
        hits = page.nodes
        nextCursor = page.nextCursor
        totalCount = try decoder.container(keyedBy: CodingKeys.self).decode(Int.self, forKey: .issueCount)
    }
}

/// The results of one GitHub search.
public struct GitHubSearchResults: Sendable, Equatable {
    public var items: ItemHits
    public var repositories: [RepositoryHit]

    public init(items: ItemHits, repositories: [RepositoryHit]) {
        self.items = items
        self.repositories = repositories
    }
}

// `search` and `searchItems` don't use `retryingReads`, because it waits for the rate limit to reset.
// The user is waiting for the results, so these methods throw the rate-limit error at once and the tab shows a message.
extension GitHubClient {
    /// Searches GitHub with one request. Returns the first 20 pull requests and issues, in any state,
    /// and the first 5 repositories.
    ///
    /// - Parameter query: The search text, which can contain GitHub's qualifiers.
    public func search(_ query: String) async throws -> GitHubSearchResults {
        struct Found: Decodable, Sendable {
            let items: ItemHits
            let repositories: Connection<RepositoryHit>
        }
        let found = try await graphQL(
            """
            query($q: String!) {
              items: search(query: $q, type: ISSUE, first: 20) { \(ItemHits.fields) }
              repositories: search(query: $q, type: REPOSITORY, first: 5) {
                nodes { ... on Repository { name owner { login } isPrivate description } }
              }
            }
            """,
            variables: ["q": .string(query)], as: Found.self
        )
        return GitHubSearchResults(items: found.items, repositories: found.repositories.nodes)
    }

    /// Loads the next 20 pull requests and issues of a search.
    ///
    /// - Parameters:
    ///   - query: The same text that was passed to `search(_:)`.
    ///   - cursor: The `nextCursor` of the previous page.
    public func searchItems(_ query: String, after cursor: String) async throws -> ItemHits {
        struct Found: Decodable, Sendable { let items: ItemHits }
        return try await graphQL(
            """
            query($q: String!, $after: String!) {
              items: search(query: $q, type: ISSUE, first: 20, after: $after) { \(ItemHits.fields) }
            }
            """,
            variables: ["q": .string(query), "after": .string(cursor)], as: Found.self
        ).items
    }
}
