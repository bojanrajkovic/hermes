import Foundation

/// The side of a diff a line is on.
public enum DiffSide: String, Sendable, Hashable, Codable {
    /// The base version: deleted lines.
    case left = "LEFT"
    /// The head version: added and unchanged lines.
    case right = "RIGHT"
}

/// A submitted or pending review.
public struct Review: Sendable, Hashable, Identifiable, Codable {
    public enum State: String, Sendable, Hashable, Codable {
        /// Started but not submitted. Only its author sees it.
        case pending = "PENDING"
        case commented = "COMMENTED"
        case approved = "APPROVED"
        case changesRequested = "CHANGES_REQUESTED"
        case dismissed = "DISMISSED"
    }

    /// The GraphQL node ID.
    public let id: String
    /// Nil when the author's account was deleted.
    public let author: User?
    public let state: State
    /// The summary, as Markdown. Empty when the review has only line comments.
    public let body: String
    /// Nil while the review is pending.
    public let submittedAt: Date?
    /// The reactions to the summary.
    public var reactions: [ReactionGroup]

    private enum CodingKeys: String, CodingKey {
        case id, author, state, body, submittedAt, reactions = "reactionGroups"
    }

    public init(id: String, author: User?, state: State, body: String, submittedAt: Date?, reactions: [ReactionGroup]) {
        self.id = id
        self.author = author
        self.state = state
        self.body = body
        self.submittedAt = submittedAt
        self.reactions = reactions
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        author = try container.decodeIfPresent(User.self, forKey: .author)
        state = try container.decode(State.self, forKey: .state)
        body = try container.decode(String.self, forKey: .body)
        submittedAt = try container.decodeIfPresent(Date.self, forKey: .submittedAt)
        reactions = try container.decodeReactions(forKey: .reactions)
    }
}

/// Someone asked to review a pull request.
public enum RequestedReviewer: Sendable, Hashable {
    case user(User)
    case team(name: String, slug: String)
}

extension RequestedReviewer: Codable {
    private enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case name, slug
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if try container.decode(String.self, forKey: .typename) == "Team" {
            self = .team(
                name: try container.decode(String.self, forKey: .name),
                slug: try container.decode(String.self, forKey: .slug)
            )
        } else {
            self = .user(try User(from: decoder))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .user(let user):
            try user.encode(to: encoder)
        case .team(let name, let slug):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode("Team", forKey: .typename)
            try container.encode(name, forKey: .name)
            try container.encode(slug, forKey: .slug)
        }
    }
}

/// A commit on a pull request.
public struct Commit: Sendable, Hashable, Identifiable {
    /// The commit's SHA.
    public let oid: String
    /// The first line of the commit message.
    public let headline: String

    public var id: String { oid }

    public init(oid: String, headline: String) {
        self.oid = oid
        self.headline = headline
    }
}

extension Commit: Codable {
    private enum CodingKeys: String, CodingKey {
        case oid
        case headline = "messageHeadline"
    }
}

/// A thread of review comments on one place in the diff.
public struct ReviewThread: Sendable, Hashable, Identifiable {
    /// The GraphQL node ID. Replies are addressed to it.
    public let id: String
    /// The file's path in the repository.
    public let path: String
    /// The line the thread ends on, in the current diff. Nil when the thread
    /// is outdated and its line is no longer part of the diff.
    public let line: Int?
    /// The first line of a multi-line thread. Nil for a single-line thread.
    public let startLine: Int?
    /// The side `line` is on.
    public let diffSide: DiffSide
    /// The side `startLine` is on. Nil for a single-line thread.
    public let startDiffSide: DiffSide?
    public let isResolved: Bool
    /// True when a later commit changed the lines the thread is on.
    public let isOutdated: Bool
    /// Oldest first.
    public var comments: [Comment]

    public init(
        id: String, path: String, line: Int?, startLine: Int?, diffSide: DiffSide, startDiffSide: DiffSide?,
        isResolved: Bool, isOutdated: Bool, comments: [Comment]
    ) {
        self.id = id
        self.path = path
        self.line = line
        self.startLine = startLine
        self.diffSide = diffSide
        self.startDiffSide = startDiffSide
        self.isResolved = isResolved
        self.isOutdated = isOutdated
        self.comments = comments
    }
}

extension ReviewThread: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, path, line, startLine, diffSide, startDiffSide, isResolved, isOutdated, comments
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        path = try container.decode(String.self, forKey: .path)
        line = try container.decodeIfPresent(Int.self, forKey: .line)
        startLine = try container.decodeIfPresent(Int.self, forKey: .startLine)
        diffSide = try container.decode(DiffSide.self, forKey: .diffSide)
        startDiffSide = try container.decodeIfPresent(DiffSide.self, forKey: .startDiffSide)
        isResolved = try container.decode(Bool.self, forKey: .isResolved)
        isOutdated = try container.decode(Bool.self, forKey: .isOutdated)
        comments = try container.decode(Connection<Comment>.self, forKey: .comments).nodes
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(path, forKey: .path)
        try container.encodeIfPresent(line, forKey: .line)
        try container.encodeIfPresent(startLine, forKey: .startLine)
        try container.encode(diffSide, forKey: .diffSide)
        try container.encodeIfPresent(startDiffSide, forKey: .startDiffSide)
        try container.encode(isResolved, forKey: .isResolved)
        try container.encode(isOutdated, forKey: .isOutdated)
        try container.encode(Connection(comments), forKey: .comments)
    }
}

/// A pull request's description, conversation, reviews, and commits.
public struct PullRequestDetail: Sendable, Hashable, Identifiable {
    /// The GraphQL node ID. `ReviewSubmission` needs it.
    public let id: String
    /// Markdown.
    public let body: String
    /// The reactions to the description.
    public var reactions: [ReactionGroup]
    /// Conversation comments, oldest first. Review comments are in `reviewThreads`.
    public var comments: [Comment]
    /// Oldest first.
    public var reviews: [Review]
    public let requestedReviewers: [RequestedReviewer]
    /// Oldest first.
    public let commits: [Commit]
    public var reviewThreads: [ReviewThread]

    public init(
        id: String, body: String, reactions: [ReactionGroup], comments: [Comment], reviews: [Review],
        requestedReviewers: [RequestedReviewer], commits: [Commit], reviewThreads: [ReviewThread]
    ) {
        self.id = id
        self.body = body
        self.reactions = reactions
        self.comments = comments
        self.reviews = reviews
        self.requestedReviewers = requestedReviewers
        self.commits = commits
        self.reviewThreads = reviewThreads
    }
}

extension PullRequestDetail: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, body, reactionGroups, comments, reviews, reviewRequests, commits, reviewThreads
    }

    // Null when the requested reviewer is a team the viewer cannot see.
    private struct Request: Codable { let requestedReviewer: RequestedReviewer? }
    private struct CommitNode: Codable { let commit: Commit }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        body = try container.decode(String.self, forKey: .body)
        reactions = try container.decodeReactions(forKey: .reactionGroups)
        comments = try container.decode(Connection<Comment>.self, forKey: .comments).nodes
        reviews = try container.decode(Connection<Review>.self, forKey: .reviews).nodes
        requestedReviewers = try container.decode(Connection<Request>.self, forKey: .reviewRequests)
            .nodes.compactMap(\.requestedReviewer)
        commits = try container.decode(Connection<CommitNode>.self, forKey: .commits).nodes.map(\.commit)
        reviewThreads = try container.decode(Connection<ReviewThread>.self, forKey: .reviewThreads).nodes
    }

    /// Writes the shape `init(from:)` reads, for the store's cache.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(body, forKey: .body)
        try container.encode(reactions, forKey: .reactionGroups)
        try container.encode(Connection(comments), forKey: .comments)
        try container.encode(Connection(reviews), forKey: .reviews)
        try container.encode(Connection(requestedReviewers.map(Request.init)), forKey: .reviewRequests)
        try container.encode(Connection(commits.map(CommitNode.init)), forKey: .commits)
        try container.encode(Connection(reviewThreads), forKey: .reviewThreads)
    }
}

/// What changes when someone pushes to or edits a pull request, and which
/// files the viewer marked viewed.
public struct PullRequestRevision: Sendable, Hashable, Codable {
    /// The head commit's SHA.
    public let headOID: String
    /// When GitHub last recorded activity. Marking a file viewed does not change it.
    public let updatedAt: Date
    /// The paths the viewer marked viewed on GitHub. GitHub unmarks a file
    /// when a push changes it, so a missing path is unviewed.
    public var viewedPaths: Set<String>

    public init(headOID: String, updatedAt: Date, viewedPaths: Set<String> = []) {
        self.headOID = headOID
        self.updatedAt = updatedAt
        self.viewedPaths = viewedPaths
    }
}

/// The first page of a `pullRequestRevision` query.
struct PullRequestRevisionPage: Decodable, Sendable {
    let headRefOid: String
    let updatedAt: Date
    let files: Connection<ChangedFile>?

    var revision: PullRequestRevision {
        PullRequestRevision(headOID: headRefOid, updatedAt: updatedAt, viewedPaths: ChangedFile.viewed(files?.nodes ?? []))
    }
}

/// A file in a pull request and whether the viewer marked it viewed.
struct ChangedFile: Decodable, Sendable {
    let path: String
    /// `VIEWED`, `UNVIEWED`, or `DISMISSED`, which means the file changed after it was viewed.
    let viewerViewedState: String

    static let fields = "path viewerViewedState"

    static func viewed(_ files: [ChangedFile]) -> Set<String> {
        Set(files.filter { $0.viewerViewedState == "VIEWED" }.map(\.path))
    }
}
