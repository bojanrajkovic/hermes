import Foundation

/// The combined review outcome GitHub computes for a pull request.
public enum ReviewDecision: String, Sendable, Hashable, Codable {
    case approved = "APPROVED"
    case changesRequested = "CHANGES_REQUESTED"
    case reviewRequired = "REVIEW_REQUIRED"
}

/// Whether a pull request merges cleanly into its base.
public enum MergeableState: String, Sendable, Hashable, Codable {
    case mergeable = "MERGEABLE"
    /// The pull request has merge conflicts.
    case conflicting = "CONFLICTING"
    /// GitHub has not computed the answer yet.
    case unknown = "UNKNOWN"
}

/// The state of a commit status, and of the rollup of all checks on a commit.
public enum StatusState: String, Sendable, Hashable, Codable {
    case success = "SUCCESS"
    case failure = "FAILURE"
    case error = "ERROR"
    case pending = "PENDING"
    /// A required check has not reported yet.
    case expected = "EXPECTED"
}

/// What the checks on a pull request's head commit amount to.
public enum ChecksRollup: String, Sendable, Hashable, Codable {
    case passed
    /// A check is queued or running, and no required check has failed.
    case pending
    /// A check failed. After `GitHubClient.pullRequests(ids:perRequest:)`, a check the base branch requires.
    case failed
    /// Checks failed, but none that the base branch requires, and every required check has finished.
    case optionalFailed
    /// A required check never reported, and no other required check failed or is running.
    case missing

    init(_ state: StatusState) {
        switch state {
        case .success: self = .passed
        case .failure, .error: self = .failed
        case .pending, .expected: self = .pending
        }
    }

    /// Whether a required check failed or never reported.
    public var isFailing: Bool { self == .failed || self == .missing }

    /// Returns a pull request's `checkState`, based on GitHub's rollup and the state of the required checks.
    ///
    /// - Parameters:
    ///   - rollup: GitHub's rollup. Nil when the commit has no checks.
    ///   - required: The outcomes of the required checks that reported.
    ///   - isMissingOne: Whether a required check is missing.
    static func settled(_ rollup: ChecksRollup?, required: [Check.Outcome], isMissingOne: Bool) -> ChecksRollup? {
        if required.contains(.failed) { return .failed }
        if required.contains(.pending) { return .pending }
        if isMissingOne { return .missing }
        return rollup == .failed ? .optionalFailed : rollup
    }
}

/// A pull request's place in a stack of dependent pull requests.
public struct StackEntry: Sendable, Hashable, Codable {
    /// The stack's node ID.
    public let stackID: String
    /// The stack's number within its repository.
    public let stackNumber: Int
    /// How many pull requests the stack has, including merged or closed ones.
    public let size: Int
    /// The branch the bottom of the stack targets.
    public let baseRefName: String
    /// The 1-based position, counted from the bottom of the stack.
    public let position: Int

    public init(stackID: String, stackNumber: Int, size: Int, baseRefName: String, position: Int) {
        self.stackID = stackID
        self.stackNumber = stackNumber
        self.size = size
        self.baseRefName = baseRefName
        self.position = position
    }
}

/// Someone a pull request asks for a review.
public enum Reviewer: Sendable, Hashable, Codable {
    case user(login: String)
    case team(organization: String, slug: String)
}

/// A pull request, with what a list row shows.
public struct PullRequest: Sendable, Hashable, Identifiable {
    /// The GraphQL node ID.
    public let id: String
    public let number: Int
    public let title: String
    public let url: URL
    public let repository: RepositoryRef
    /// Nil when the author's account was deleted.
    public let author: User?
    public let isDraft: Bool
    public let createdAt: Date
    public let updatedAt: Date
    public let headRefName: String
    public let baseRefName: String
    /// Whether the head branch is in another repository, such as a fork.
    public let isCrossRepository: Bool
    /// The head commit's SHA.
    public let headOID: String
    /// Nil when the repository does not require reviews and nobody reviewed.
    public let reviewDecision: ReviewDecision?
    public let additions: Int
    public let deletions: Int
    public let changedFileCount: Int
    public let mergeable: MergeableState
    public let labels: [GitHubLabel]
    /// The rollup of every check on the head commit. Nil when it has none.
    public internal(set) var checkState: ChecksRollup?
    /// Nil when the pull request is not part of a stack.
    public let stack: StackEntry?
    /// The numbers of the issues that merging this pull request closes.
    public let closingIssueNumbers: [Int]
    /// The method GitHub will merge with once requirements pass. `nil` when auto-merge is off.
    public let autoMergeMethod: MergeMethod?
    /// The people and teams asked for a review who have not given one. At most 20.
    public let requestedReviewers: [Reviewer]
    /// The commit the viewer's latest submitted review was on. Nil when the viewer has not reviewed.
    public let viewerReviewedCommit: String?
    public let state: LinkedPullRequest.State

    public init(
        id: String, number: Int, title: String, url: URL, repository: RepositoryRef, author: User?,
        isDraft: Bool, createdAt: Date, updatedAt: Date, headRefName: String, baseRefName: String,
        headOID: String, reviewDecision: ReviewDecision?, additions: Int, deletions: Int,
        changedFileCount: Int, mergeable: MergeableState, labels: [GitHubLabel], checkState: ChecksRollup?,
        stack: StackEntry?, closingIssueNumbers: [Int], autoMergeMethod: MergeMethod? = nil,
        requestedReviewers: [Reviewer] = [], viewerReviewedCommit: String? = nil,
        state: LinkedPullRequest.State = .open, isCrossRepository: Bool = false
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.url = url
        self.repository = repository
        self.author = author
        self.isDraft = isDraft
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.headOID = headOID
        self.reviewDecision = reviewDecision
        self.additions = additions
        self.deletions = deletions
        self.changedFileCount = changedFileCount
        self.mergeable = mergeable
        self.labels = labels
        self.checkState = checkState
        self.stack = stack
        self.closingIssueNumbers = closingIssueNumbers
        self.autoMergeMethod = autoMergeMethod
        self.requestedReviewers = requestedReviewers
        self.viewerReviewedCommit = viewerReviewedCommit
        self.state = state
        self.isCrossRepository = isCrossRepository
    }

    /// The branch whose rules decide what merging requires. GitHub applies the rules of the
    /// stack's target branch to every pull request in the stack, even to one whose own base is
    /// another branch in the stack.
    public var rulesBranch: String { stack?.baseRefName ?? baseRefName }
}

extension PullRequest: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, number, title, url, repository, author, isDraft, createdAt, updatedAt, headRefName
        case baseRefName, headRefOid, reviewDecision, additions, deletions, changedFiles, mergeable
        case labels, commits, stack, stackEntry, closingIssuesReferences, autoMergeRequest
        case reviewRequests, viewerLatestReview, state, isCrossRepository
        /// The store's cache writes this key, because GitHub's rollup has no value for `optionalFailed` or `missing`.
        case checkState
    }

    private struct HeadCommit: Codable {
        struct Commit: Codable {
            struct Rollup: Codable { let state: StatusState }
            let statusCheckRollup: Rollup?
        }
        let commit: Commit
    }

    private struct Stack: Codable {
        let id: String
        let number: Int
        let size: Int
        let baseRefName: String
    }

    private struct AutoMerge: Codable { let mergeMethod: MergeMethod }
    private struct ReviewRequest: Codable {
        struct Requested: Codable {
            struct Organization: Codable { let login: String }
            let login: String?
            let slug: String?
            let organization: Organization?
        }
        /// Nil when the viewer may not see the team.
        let requestedReviewer: Requested?

        init(_ reviewer: Reviewer) {
            switch reviewer {
            case .user(let login):
                requestedReviewer = Requested(login: login, slug: nil, organization: nil)
            case .team(let organization, let slug):
                requestedReviewer = Requested(login: nil, slug: slug, organization: .init(login: organization))
            }
        }

        var reviewer: Reviewer? {
            if let slug = requestedReviewer?.slug, let organization = requestedReviewer?.organization {
                .team(organization: organization.login, slug: slug)
            } else {
                requestedReviewer?.login.map { .user(login: $0) }
            }
        }
    }

    private struct Review: Codable {
        struct Commit: Codable { let oid: String }
        let state: String
        let commit: Commit?
    }

    private struct Position: Codable { let position: Int }
    private struct Number: Codable { let number: Int }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        number = try container.decode(Int.self, forKey: .number)
        title = try container.decode(String.self, forKey: .title)
        url = try container.decode(URL.self, forKey: .url)
        repository = try container.decode(RepositoryRef.self, forKey: .repository)
        author = try container.decodeIfPresent(User.self, forKey: .author)
        isDraft = try container.decode(Bool.self, forKey: .isDraft)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        headRefName = try container.decode(String.self, forKey: .headRefName)
        baseRefName = try container.decode(String.self, forKey: .baseRefName)
        isCrossRepository = try container.decode(Bool.self, forKey: .isCrossRepository)
        headOID = try container.decode(String.self, forKey: .headRefOid)
        reviewDecision = try container.decodeIfPresent(ReviewDecision.self, forKey: .reviewDecision)
        additions = try container.decode(Int.self, forKey: .additions)
        deletions = try container.decode(Int.self, forKey: .deletions)
        changedFileCount = try container.decode(Int.self, forKey: .changedFiles)
        mergeable = try container.decode(MergeableState.self, forKey: .mergeable)
        labels = try container.decode(Connection<GitHubLabel>.self, forKey: .labels).nodes
        checkState = try container.decodeIfPresent(ChecksRollup.self, forKey: .checkState)
            ?? container.decode(Connection<HeadCommit>.self, forKey: .commits)
            .nodes.last?.commit.statusCheckRollup.map { ChecksRollup($0.state) }
        closingIssueNumbers = try container.decode(Connection<Number>.self, forKey: .closingIssuesReferences)
            .nodes.map(\.number)
        autoMergeMethod = try container.decodeIfPresent(AutoMerge.self, forKey: .autoMergeRequest)?.mergeMethod
        requestedReviewers = try container.decodeIfPresent(Connection<ReviewRequest>.self, forKey: .reviewRequests)?
            .nodes.compactMap(\.reviewer) ?? []
        // A review the viewer started on github.com and has not submitted is not a review yet.
        let review = try container.decodeIfPresent(Review.self, forKey: .viewerLatestReview)
        viewerReviewedCommit = review?.state == "PENDING" ? nil : review?.commit?.oid
        state = try container.decode(LinkedPullRequest.State.self, forKey: .state)

        let stack = try container.decodeIfPresent(Stack.self, forKey: .stack)
        let position = try container.decodeIfPresent(Position.self, forKey: .stackEntry)?.position
        if let stack, let position {
            self.stack = StackEntry(
                stackID: stack.id, stackNumber: stack.number, size: stack.size,
                baseRefName: stack.baseRefName, position: position
            )
        } else {
            self.stack = nil
        }
    }

    /// Writes the shape `init(from:)` reads, for the store's cache.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(number, forKey: .number)
        try container.encode(title, forKey: .title)
        try container.encode(url, forKey: .url)
        try container.encode(repository, forKey: .repository)
        try container.encodeIfPresent(author, forKey: .author)
        try container.encode(isDraft, forKey: .isDraft)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(headRefName, forKey: .headRefName)
        try container.encode(baseRefName, forKey: .baseRefName)
        try container.encode(isCrossRepository, forKey: .isCrossRepository)
        try container.encode(headOID, forKey: .headRefOid)
        try container.encodeIfPresent(reviewDecision, forKey: .reviewDecision)
        try container.encode(additions, forKey: .additions)
        try container.encode(deletions, forKey: .deletions)
        try container.encode(changedFileCount, forKey: .changedFiles)
        try container.encode(mergeable, forKey: .mergeable)
        try container.encode(Connection(labels), forKey: .labels)
        // `checkState` carries the rollup, so the commit list the decoder also requires stays empty.
        try container.encode(Connection<HeadCommit>([]), forKey: .commits)
        try container.encodeIfPresent(checkState, forKey: .checkState)
        try container.encode(Connection(closingIssueNumbers.map(Number.init)), forKey: .closingIssuesReferences)
        try container.encodeIfPresent(autoMergeMethod.map(AutoMerge.init), forKey: .autoMergeRequest)
        try container.encode(Connection(requestedReviewers.map(ReviewRequest.init)), forKey: .reviewRequests)
        try container.encodeIfPresent(
            viewerReviewedCommit.map { Review(state: "COMMENTED", commit: .init(oid: $0)) }, forKey: .viewerLatestReview
        )
        try container.encode(state, forKey: .state)
        if let stack {
            try container.encode(
                Stack(id: stack.stackID, number: stack.stackNumber, size: stack.size, baseRefName: stack.baseRefName),
                forKey: .stack
            )
            try container.encode(Position(position: stack.position), forKey: .stackEntry)
        }
    }
}

// MARK: Bot filter

extension PullRequest {
    /// True when something is wrong that a person has to look at: a check
    /// failed, required or not, or there are merge conflicts.
    public var needsAttention: Bool {
        checkState == .failed || checkState == .optionalFailed || mergeable == .conflicting
    }

    /// Whether the pull request list shows this pull request.
    ///
    /// Pull requests by people are always shown. Pull requests by bots are
    /// shown only when `needsAttention` is true.
    ///
    /// - Parameter showingAllBots: Pass `true` to show every bot pull request.
    public func isShown(showingAllBots: Bool) -> Bool {
        showingAllBots || author?.isBot != true || needsAttention
    }
}

// MARK: Stacks

/// The pull requests of one stack that are in a list, bottom first.
public struct PullRequestStack: Sendable, Hashable, Identifiable {
    /// The stack's node ID.
    public let id: String
    /// The stack's number within its repository.
    public let number: Int
    /// How many pull requests the stack has. This can exceed
    /// `pullRequests.count` when some are merged, closed, or filtered out.
    public let size: Int
    /// The branch the bottom of the stack targets.
    public let baseRefName: String
    /// Ordered by position, bottom of the stack first.
    public let pullRequests: [PullRequest]

    public init(id: String, number: Int, size: Int, baseRefName: String, pullRequests: [PullRequest]) {
        self.id = id
        self.number = number
        self.size = size
        self.baseRefName = baseRefName
        self.pullRequests = pullRequests
    }
}

/// A row group in a pull request list: one unstacked pull request, or a stack.
public enum PullRequestGroup: Sendable, Hashable, Identifiable {
    case single(PullRequest)
    case stack(PullRequestStack)

    public var id: String {
        switch self {
        case .single(let pullRequest): pullRequest.id
        case .stack(let stack): stack.id
        }
    }
}

extension PullRequest {
    /// Groups pull requests into stacks.
    ///
    /// Each stack appears once, where its first member was in `pullRequests`,
    /// with its members ordered by position. Unstacked pull requests keep
    /// their place as `.single`.
    public static func grouped(_ pullRequests: [PullRequest]) -> [PullRequestGroup] {
        let stacked = pullRequests.compactMap { pullRequest in
            pullRequest.stack.map { (entry: $0, pullRequest: pullRequest) }
        }
        let members = Dictionary(grouping: stacked, by: \.entry.stackID)
        var emitted: Set<String> = []

        return pullRequests.compactMap { pullRequest in
            guard let entry = pullRequest.stack else { return .single(pullRequest) }
            guard emitted.insert(entry.stackID).inserted else { return nil }
            return .stack(PullRequestStack(
                id: entry.stackID, number: entry.stackNumber, size: entry.size, baseRefName: entry.baseRefName,
                pullRequests: members[entry.stackID, default: []]
                    .sorted { $0.entry.position < $1.entry.position }
                    .map(\.pullRequest)
            ))
        }
    }
}
