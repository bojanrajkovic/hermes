import Foundation

private let userFields = "__typename login avatarUrl"
extension PullRequest {
    /// The GraphQL fields that a query selects to decode a `PullRequest` or a `LoadedPullRequest`.
    public static let fields = """
        id number title url state isDraft createdAt updatedAt headRefName baseRefName headRefOid isCrossRepository
        reviewDecision additions deletions changedFiles mergeable mergeStateStatus autoMergeRequest { mergeMethod }
        repository { name owner { login } }
        author { \(userFields) }
        labels(first: 20) { nodes { name color } }
        commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
        stack { id number size baseRefName }
        stackEntry { position }
        closingIssuesReferences(first: 20) { nodes { number repository { name owner { login } } } }
        reviewRequests(first: 20) {
          nodes { requestedReviewer { ... on User { login } ... on Bot { login } ... on Team { slug organization { login } } } }
        }
        viewerLatestReview { state commit { oid } }
        """
}

let reactionFields = "reactionGroups { content viewerHasReacted reactors { totalCount } }"
let commentFields = "id databaseId author { \(userFields) } body createdAt \(reactionFields)"

// MARK: Profile

extension GitHubClient {
    /// Loads the signed-in user's profile and organizations.
    ///
    /// The profile comes from REST because GraphQL's `email` field needs a
    /// token scope that `gh` does not request.
    public func viewer() async throws -> ViewerProfile {
        let user = try await get("/user", as: RESTUser.self)
        let organizations = try await graphQL(
            "{ viewer { organizations(first: 100) { nodes { login name avatarUrl viewerCanAdminister } } } }",
            as: OrganizationsData.self
        )
        return ViewerProfile(user: user, organizations: organizations)
    }

    /// The teams the signed-in user is on, in every organization. At most 100.
    public func viewerTeams() async throws -> Set<Reviewer> {
        struct Team: Decodable, Sendable {
            struct Organization: Decodable, Sendable { let login: String }
            let slug: String
            let organization: Organization
        }
        return Set(try await get("/user/teams?per_page=100", as: [Team].self).map {
            .team(organization: $0.organization.login, slug: $0.slug)
        })
    }
}

// MARK: Pull requests

extension GitHubClient {
    // GitHub spends about 100 ms on each pull request's fields, and the pages
    // of a search load one after another. So the search asks for IDs only, and
    // the fields load by ID in small requests that run at the same time.
    private static let pullRequestIDsQuery = """
        query($q: String!, $after: String) {
          search(query: $q, type: ISSUE, first: 100, after: $after) {
            pageInfo { hasNextPage endCursor }
            nodes { ... on PullRequest { id repository { viewerPermission } } }
          }
        }
        """

    private static let pullRequestsQuery = """
        query($ids: [ID!]!) {
          nodes(ids: $ids) {
            ... on PullRequest {
              \(PullRequest.fields)
            }
          }
        }
        """

    /// The node IDs of the pull requests a search finds, in its order, without
    /// repeats. Stops at GitHub's limit of 1,000 results.
    ///
    /// - Parameter query: A search query, usually from `PullRequestSearch`.
    public func pullRequestIDs(matching query: String) async throws -> [String] {
        try await pullRequestHits(matching: query).map(\.id)
    }

    /// The pull requests a search finds, in its order, without repeats, each
    /// with whether the viewer can push to its repository. Stops at GitHub's
    /// limit of 1,000 results.
    ///
    /// - Parameter query: A search query, usually from `PullRequestSearch`.
    public func pullRequestHits(matching query: String) async throws -> [PullRequestHit] {
        var hits: [PullRequestHit] = []
        var seen: Set<String> = []
        var cursor: String?
        repeat {
            let variables: [String: JSONValue] = ["q": .string(query), "after": JSONValue(cursor)]
            let page = try await retryingReads {
                try await self.graphQL(Self.pullRequestIDsQuery, variables: variables, as: SearchData<PullRequestHit>.self).search
            }
            // A pull request opened while the pages load shifts the results by
            // one, so the next page repeats the last entry of this one.
            hits += page.nodes.filter { seen.insert($0.id).inserted }
            cursor = page.nextCursor
        } while cursor != nil
        return hits
    }

    /// What each of several searches finds, in the order of `queries`, in one request.
    /// A refresh runs its searches this way: GitHub charges a request at least one point,
    /// however little it asks for. A search with more than 100 results runs again on its own.
    public func pullRequestHits(matchingEach queries: [String]) async throws -> [[PullRequestHit]] {
        let parameters = queries.indices.map { "$q\($0): String!" }.joined(separator: ", ")
        let searches = queries.indices.map {
            "s\($0): search(query: $q\($0), type: ISSUE, first: 100) { pageInfo { hasNextPage endCursor } nodes { ... on PullRequest { id repository { viewerPermission } } } }"
        }
        let query = "query(\(parameters)) { \(searches.joined(separator: " ")) }"
        let variables = Dictionary(uniqueKeysWithValues: queries.enumerated().map { ("q\($0)", JSONValue.string($1)) })
        let found = try await retryingReads {
            try await self.graphQL(query, variables: variables, as: [String: Connection<PullRequestHit>].self)
        }

        var hits: [[PullRequestHit]] = []
        for (index, query) in queries.enumerated() {
            guard let page = found["s\(index)"] else { throw GitHubError.decoding(description: "s\(index)") }
            hits.append(page.nextCursor == nil ? page.nodes : try await pullRequestHits(matching: query))
        }
        return hits
    }

    /// Loads pull requests by node ID, in the order of `ids`. An ID that no
    /// longer names a pull request is left out.
    ///
    /// - Parameter perRequest: How many to ask for at once. GitHub spends about 100 ms on each,
    ///   and charges each request a point. 10 shows a first load's progress sooner; a refresh
    ///   asks for more, to spend fewer points.
    public func pullRequests(ids: [String], perRequest: Int = 10) async throws -> [PullRequest] {
        // At most 2 requests run at once: more in a large organization trips GitHub's
        // secondary rate limit on bursts.
        let chunks = stride(from: 0, to: ids.count, by: perRequest).map { Array(ids[$0..<min($0 + perRequest, ids.count)]) }
        var byID: [String: LoadedPullRequest] = [:]
        try await withThrowingTaskGroup(of: [LoadedPullRequest].self) { group in
            for (index, chunk) in chunks.enumerated() {
                if index >= 2, let loaded = try await group.next() {
                    for one in loaded { byID[one.pullRequest.id] = one }
                }
                group.addTask {
                    try await self.retryingReads {
                        try await self.graphQL(
                            Self.pullRequestsQuery, variables: ["ids": .array(chunk.map(JSONValue.string))], as: NodesData.self
                        ).nodes
                    }
                }
            }
            for try await loaded in group {
                for one in loaded { byID[one.pullRequest.id] = one }
            }
        }
        return try await settlingChecks(ids.compactMap { byID[$0] })
    }

    /// Queries the required checks of each pull request whose `needsSettling` is true, and sets
    /// the pull request's `checkState` from the result. The query passes each pull request's ID
    /// to `isRequired(pullRequestId:)`, so it cannot be part of `PullRequest.fields`.
    func settlingChecks(_ loaded: [LoadedPullRequest]) async throws -> [PullRequest] {
        let unsettled = loaded.filter(\.needsSettling).map(\.pullRequest)
        var rollups: [String: RequiredChecks] = [:]
        for start in stride(from: 0, to: unsettled.count, by: 25) {
            let chunk = Array(unsettled[start..<min(start + 25, unsettled.count)])
            let parameters = chunk.indices.map { "$p\($0): ID!, $b\($0): String!" }.joined(separator: ", ")
            // shortcut: reads a commit's first 100 checks, page them when a repository runs more.
            let nodes = chunk.indices.map { """
                p\($0): node(id: $p\($0)) { ... on PullRequest {
                 repository { ref(qualifiedName: $b\($0)) { \(BranchRules.fields) } }
                 commits(last: 1) { nodes { commit { statusCheckRollup {
                  contexts(first: 100) { pageInfo { hasNextPage endCursor } nodes {
                    __typename
                    ... on CheckRun { databaseId name status conclusion checkSuite { app { name } } isRequired(pullRequestId: $p\($0)) }
                    ... on StatusContext { context state isRequired(pullRequestId: $p\($0)) }
                  } }
                } } } } } }
                """
            }
            let variables = Dictionary(uniqueKeysWithValues: chunk.enumerated().flatMap { index, pullRequest in
                [("p\(index)", JSONValue.string(pullRequest.id)), ("b\(index)", .string("refs/heads/\(pullRequest.rulesBranch)"))]
            })
            let found = try await retryingReads {
                try await self.graphQL(
                    "query(\(parameters)) { \(nodes.joined(separator: " ")) }", variables: variables, as: [String: RequiredChecks?].self
                )
            }
            for (index, pullRequest) in chunk.enumerated() { rollups[pullRequest.id] = found["p\(index)"] ?? nil }
        }
        return loaded.map(\.pullRequest).map { pullRequest in
            var pullRequest = pullRequest
            if let required = rollups[pullRequest.id] {
                pullRequest.checkState = .settled(
                    pullRequest.checkState, required: required.outcomes, isMissingOne: required.isMissingOne
                )
            }
            return pullRequest
        }
    }

    /// Runs a read again, up to two more times, when GitHub answers HTTP 502
    /// or 504, which is how a GraphQL query that ran too long fails, or asks
    /// Hermes to back off for at most a minute, which is how a burst trips the
    /// secondary rate limit. Not for mutations: one may have been applied
    /// before the gateway gave up.
    func retryingReads<T: Sendable>(_ read: () async throws -> T) async throws -> T {
        for _ in 1...2 {
            do {
                return try await read()
            } catch GitHubError.http(status: 502, _), GitHubError.http(status: 504, _) {
                continue
            } catch GitHubError.rateLimited(let resetAt) where resetAt.timeIntervalSinceNow <= 60 {
                try await Task.sleep(for: .seconds(max(1, resetAt.timeIntervalSinceNow)))
            }
        }
        return try await read()
    }

    /// Loads a pull request's description, conversation, reviews, requested
    /// reviewers, commits, and review threads.
    ///
    /// Comments, reviews, and review threads are complete. The other lists
    /// hold at most their first entries: 50 requested reviewers, 250 commits,
    /// and 100 comments in one thread.
    ///
    /// - Throws: `GitHubError.graphQL` with type `NOT_FOUND` when the
    ///   repository or pull request does not exist or is not visible.
    public func pullRequestDetail(repository: RepositoryRef, number: Int) async throws -> PullRequestDetail {
        let reviewFields = "id author { \(userFields) } state body submittedAt \(reactionFields)"
        // shortcut: the first 100 comments of a thread; page them when a real
        // thread has more.
        let threadFields = """
            id path line startLine diffSide startDiffSide isResolved isOutdated
            comments(first: 100) { nodes { \(commentFields) } }
            """
        let query = """
            query($owner: String!, $name: String!, $number: Int!) {
              repository(owner: $owner, name: $name) {
                pullRequest(number: $number) {
                  id body \(reactionFields)
                  comments(first: 100) { pageInfo { hasNextPage endCursor } nodes { \(commentFields) } }
                  reviews(first: 100) { pageInfo { hasNextPage endCursor } nodes { \(reviewFields) } }
                  reviewRequests(first: 50) {
                    nodes { requestedReviewer { __typename ... on Actor { login avatarUrl } ... on Team { name slug } } }
                  }
                  commits(first: 250) { nodes { commit { oid messageHeadline } } }
                  reviewThreads(first: 100) { pageInfo { hasNextPage endCursor } nodes { \(threadFields) } }
                }
              }
            }
            """
        let first: PullRequestDetailPage = try await pullRequestField(query, repository: repository, number: number)

        // Most pull requests fit in the first page, and then these make no request.
        func rest<Node: Decodable & Sendable>(of list: String, _ fields: String, after cursor: String?) async throws -> [Node] {
            try await remainingPages(of: list, fields: fields, after: cursor, repository: repository, number: number)
        }
        return PullRequestDetail(
            id: first.detail.id,
            body: first.detail.body,
            reactions: first.detail.reactions,
            comments: first.detail.comments + (try await rest(of: "comments", commentFields, after: first.commentsCursor)),
            reviews: first.detail.reviews + (try await rest(of: "reviews", reviewFields, after: first.reviewsCursor)),
            requestedReviewers: first.detail.requestedReviewers,
            commits: first.detail.commits,
            reviewThreads: first.detail.reviewThreads
                + (try await rest(of: "reviewThreads", threadFields, after: first.reviewThreadsCursor))
        )
    }

    /// Loads the pages of one of a pull request's lists that follow `cursor`.
    ///
    /// - Parameters:
    ///   - list: The name of the connection on `PullRequest`, such as `comments`.
    ///   - fields: The GraphQL selection for each entry.
    ///   - cursor: Where the next page starts. Nil when the list is complete.
    private func remainingPages<Node: Decodable & Sendable>(
        of list: String, fields: String, after cursor: String?, repository: RepositoryRef, number: Int
    ) async throws -> [Node] {
        let query = """
            query($owner: String!, $name: String!, $number: Int!, $after: String) {
              repository(owner: $owner, name: $name) {
                pullRequest(number: $number) {
                  page: \(list)(first: 100, after: $after) { pageInfo { hasNextPage endCursor } nodes { \(fields) } }
                }
              }
            }
            """

        var nodes: [Node] = []
        var cursor = cursor
        while let after = cursor {
            let page = try await graphQL(
                query,
                variables: [
                    "owner": .string(repository.owner), "name": .string(repository.name),
                    "number": .int(number), "after": .string(after),
                ],
                as: RepositoryData<PullRequestField<PageField<Node>>>.self
            ).repository.pullRequest.page
            nodes += page.nodes
            cursor = page.nextCursor
        }
        return nodes
    }

    /// Loads a pull request's head commit, last update time, and the files the
    /// viewer marked viewed. This is the call for polling an open pull request.
    /// A pull request with more than 100 files takes one request per 100.
    ///
    /// - Throws: `GitHubError.graphQL` with type `NOT_FOUND` when the
    ///   repository or pull request does not exist or is not visible.
    public func pullRequestRevision(repository: RepositoryRef, number: Int) async throws -> PullRequestRevision {
        let query = """
            query($owner: String!, $name: String!, $number: Int!) {
              repository(owner: $owner, name: $name) {
                pullRequest(number: $number) {
                  headRefOid updatedAt
                  files(first: 100) { pageInfo { hasNextPage endCursor } nodes { \(ChangedFile.fields) } }
                }
              }
            }
            """
        let first: PullRequestRevisionPage = try await pullRequestField(query, repository: repository, number: number)
        var revision = first.revision
        let rest: [ChangedFile] = try await remainingPages(
            of: "files", fields: ChangedFile.fields, after: first.files?.nextCursor, repository: repository, number: number
        )
        revision.viewedPaths.formUnion(ChangedFile.viewed(rest))
        return revision
    }

    /// Marks a file viewed or unviewed for the viewer, as the checkbox on
    /// GitHub's Files tab does.
    ///
    /// - Parameter path: The file's path in the pull request: the new path,
    ///   or the old path of a deleted file.
    /// - Throws: `GitHubError.graphQL` with GitHub's reason when it refuses.
    public func setFileViewed(pullRequestID: String, path: String, viewed: Bool) async throws {
        let query = viewed
            ? "mutation($input: MarkFileAsViewedInput!) { markFileAsViewed(input: $input) { clientMutationId } }"
            : "mutation($input: UnmarkFileAsViewedInput!) { unmarkFileAsViewed(input: $input) { clientMutationId } }"
        let input: [String: JSONValue] = ["pullRequestId": .string(pullRequestID), "path": .string(path)]
        _ = try await graphQL(query, variables: ["input": .object(input)], as: Ignored.self)
    }

    private func pullRequestField<T: Decodable & Sendable>(
        _ query: String, repository: RepositoryRef, number: Int
    ) async throws -> T {
        try await graphQL(
            query,
            variables: ["owner": .string(repository.owner), "name": .string(repository.name), "number": .int(number)],
            as: RepositoryData<PullRequestField<T>>.self
        ).repository.pullRequest
    }

    /// Loads a pull request's changes as unified diff text.
    ///
    /// - Throws: `GitHubError.diffTooLarge` when GitHub refuses to render the
    ///   diff. Compute it from a local clone, or build it from `pullRequestFiles`.
    public func pullRequestDiff(repository: RepositoryRef, number: Int) async throws -> String {
        do {
            let data = try await get(
                "/repos/\(repository.owner)/\(repository.name)/pulls/\(number)",
                accept: "application/vnd.github.diff"
            )
            return String(decoding: data, as: UTF8.self)
        } catch GitHubError.http(status: 406, _) {
            throw GitHubError.diffTooLarge
        }
    }
}

// MARK: Repositories and issues

extension GitHubClient {
    /// Loads the non-archived repositories a user or an organization owns that
    /// the viewer can push to, most recently pushed first, with open issue counts.
    ///
    /// The list pages through every repository with only its ID and the
    /// viewer's permission, which is cheap. Issue counts load only for the
    /// repositories kept, 100 to a request: counting for hundreds of read-only
    /// repositories in a large organization trips GitHub's secondary rate limit.
    ///
    /// - Parameter owner: The login of the user or organization.
    /// - Throws: `GitHubError.decoding` when no account has that login.
    public func repositories(owner: String) async throws -> [Repository] {
        let listQuery = """
            query($login: String!, $after: String) {
              repositoryOwner(login: $login) {
                repositories(
                  first: 100, after: $after, isArchived: false, ownerAffiliations: OWNER,
                  orderBy: { field: PUSHED_AT, direction: DESC }
                ) {
                  pageInfo { hasNextPage endCursor }
                  nodes { id viewerPermission }
                }
              }
            }
            """
        let countsQuery = """
            query($ids: [ID!]!) {
              nodes(ids: $ids) {
                ... on Repository { name owner { login } url isPrivate diskUsage issues(states: OPEN) { totalCount } }
              }
            }
            """

        var ids: [String] = []
        var cursor: String?
        repeat {
            let variables: [String: JSONValue] = ["login": .string(owner), "after": JSONValue(cursor)]
            let page = try await retryingReads {
                try await self.graphQL(listQuery, variables: variables, as: OwnerData.self).repositoryOwner.repositories
            }
            ids += page.nodes.filter { $0.viewerPermission?.canPush == true }.map(\.id)
            cursor = page.nextCursor
        } while cursor != nil

        var repositories: [Repository] = []
        for start in stride(from: 0, to: ids.count, by: 100) {
            let chunk = ids[start..<min(start + 100, ids.count)].map(JSONValue.string)
            repositories += try await retryingReads {
                try await self.graphQL(countsQuery, variables: ["ids": .array(chunk)], as: RepositoryNodes.self).nodes
            }
        }
        return repositories
    }

    /// Loads one page of a repository's open issues, most recently updated first.
    ///
    /// - Parameters:
    ///   - pageSize: How many issues to load, from 1 to 100.
    ///   - after: `IssuePage.endCursor` of the previous page. Nil loads the first page.
    /// - Throws: `GitHubError.graphQL` with type `NOT_FOUND` when the
    ///   repository does not exist or is not visible.
    public func issues(repository: RepositoryRef, pageSize: Int, after: String? = nil) async throws -> IssuePage {
        let query = """
            query($owner: String!, $name: String!, $first: Int!, $after: String) {
              repository(owner: $owner, name: $name) {
                name owner { login } url isPrivate diskUsage
                issues(first: $first, after: $after, states: OPEN, orderBy: { field: UPDATED_AT, direction: DESC }) {
                  totalCount
                  pageInfo { hasNextPage endCursor }
                  nodes {
                    id number title url state createdAt updatedAt
                    author { \(userFields) }
                    labels(first: 20) { nodes { name color } }
                    comments { totalCount }
                    assignees(first: 20) { nodes { \(userFields) } }
                    closedByPullRequestsReferences(first: 20, includeClosedPrs: true) {
                      nodes { number title state headRefName repository { name owner { login } } }
                    }
                  }
                }
              }
            }
            """

        let page = try await graphQL(
            query,
            variables: [
                "owner": .string(repository.owner), "name": .string(repository.name),
                "first": .int(pageSize), "after": JSONValue(after),
            ],
            as: RepositoryData<IssuesField>.self
        ).repository
        return IssuePage(
            items: page.issues.nodes,
            endCursor: page.issues.pageInfo?.endCursor,
            hasNextPage: page.issues.pageInfo?.hasNextPage ?? false,
            repository: page.repository
        )
    }

    /// Loads an issue's description and its first 100 comments.
    ///
    /// - Returns: The detail, and how many comments the issue has in all, which can be more
    ///   than the detail holds.
    /// - Throws: `GitHubError.graphQL` with type `NOT_FOUND` when the
    ///   repository or issue does not exist or is not visible.
    public func issueDetail(repository: RepositoryRef, number: Int) async throws -> (detail: IssueDetail, commentCount: Int) {
        let query = """
            query($owner: String!, $name: String!, $number: Int!) {
              repository(owner: $owner, name: $name) {
                issue(number: $number) {
                  body \(reactionFields)
                  comments(first: 100) { totalCount nodes { \(commentFields) } }
                }
              }
            }
            """
        let field = try await graphQL(
            query,
            variables: ["owner": .string(repository.owner), "name": .string(repository.name), "number": .int(number)],
            as: RepositoryData<IssueField>.self
        ).repository
        return (field.issue, field.commentCount)
    }
}

// MARK: Checks

extension GitHubClient {
    /// Loads every check on a commit: its check runs and its legacy commit statuses. Also loads
    /// the workflow runs that wait for approval or failed to start.
    ///
    /// - Parameter commitOID: The commit's full SHA.
    /// - Returns: The checks in GitHub's order. Every list is empty when the commit has
    ///   none, or does not exist.
    /// - Throws: `GitHubError.graphQL` with type `NOT_FOUND` when the
    ///   repository does not exist or is not visible.
    public func checks(repository: RepositoryRef, commitOID: String) async throws -> CommitCheckList {
        let query = """
            query($owner: String!, $name: String!, $oid: GitObjectID!, $after: String, $paging: Boolean!) {
              repository(owner: $owner, name: $name) {
                object(oid: $oid) {
                  ... on Commit {
                    statusCheckRollup {
                      contexts(first: 100, after: $after) {
                        pageInfo { hasNextPage endCursor }
                        nodes {
                          __typename
                          ... on CheckRun {
                            databaseId name status conclusion startedAt completedAt detailsUrl
                            checkSuite { app { name } workflowRun { databaseId workflow { name } } }
                          }
                          ... on StatusContext { context state targetUrl description }
                        }
                      }
                    }
                    checkSuites(first: 100) @skip(if: $paging) {
                      nodes { conclusion workflowRun { databaseId workflow { name } } }
                    }
                  }
                }
              }
            }
            """

        var checks: [Check] = []
        var suites: [ChecksField.Commit.Suite] = []
        var cursor: String?
        repeat {
            let commit = try await graphQL(
                query,
                variables: [
                    "owner": .string(repository.owner), "name": .string(repository.name),
                    "oid": .string(commitOID), "after": JSONValue(cursor), "paging": .bool(cursor != nil),
                ],
                as: RepositoryData<ChecksField>.self
            ).repository.object
            // shortcut: reads the first 100 suites only; page them if a commit ever has more.
            if cursor == nil { suites = commit?.checkSuites?.nodes ?? [] }
            let page = commit?.statusCheckRollup?.contexts
            checks += page?.nodes ?? []
            cursor = page?.nextCursor
        } while cursor != nil
        return CommitCheckList(
            checks: checks, awaitingApproval: suites.compactMap(\.awaitingApproval),
            failedToStart: ChecksField.Commit.Suite.failedToStart(suites)
        )
    }

    /// Approves a workflow run that waits for a maintainer, such as one from a fork, so it runs.
    ///
    /// - Parameter runID: A run from `CommitCheckList.awaitingApproval`.
    /// - Throws: `GitHubError.http` with GitHub's reason, for example 403 when the viewer may
    ///   not approve runs in the repository, or when the run does not need approval.
    public func approveWorkflowRun(repository: RepositoryRef, runID: Int) async throws {
        try await post("/repos/\(repository.owner)/\(repository.name)/actions/runs/\(runID)/approve")
    }

    /// The pull request numbers of a stack, from its bottom up.
    ///
    /// - Parameter number: The stack's number in the repository, as in `github.com/<owner>/<repo>/stack/<number>`.
    /// - Throws: `GitHubError.http` with status 404 when the repository has no such stack.
    public func stackPullRequests(repository: RepositoryRef, number: Int) async throws -> [Int] {
        struct Stack: Decodable, Sendable {
            struct Member: Decodable, Sendable { let number: Int }
            let pull_requests: [Member]
        }
        return try await get("/repos/\(repository.owner)/\(repository.name)/stacks/\(number)", as: Stack.self).pull_requests.map(\.number)
    }

    /// Runs one GitHub Actions job again, with the jobs that depend on it.
    ///
    /// - Parameter jobID: `CheckRun.databaseID` of a run whose `workflow` is not nil.
    /// - Throws: `GitHubError.http` with GitHub's reason, for example when the
    ///   viewer may not run workflows in the repository or the run is too old.
    public func rerunJob(repository: RepositoryRef, jobID: Int) async throws {
        try await post("/repos/\(repository.owner)/\(repository.name)/actions/jobs/\(jobID)/rerun")
    }

    /// Runs the failed and cancelled jobs of a workflow run again, with the jobs that depend on them.
    ///
    /// - Parameter runID: `CheckRun.Workflow.runID`.
    /// - Throws: As `rerunJob(repository:jobID:)`.
    public func rerunFailedJobs(repository: RepositoryRef, runID: Int) async throws {
        try await post("/repos/\(repository.owner)/\(repository.name)/actions/runs/\(runID)/rerun-failed-jobs")
    }

    /// Downloads the log of a GitHub Actions job as text.
    ///
    /// - Parameter jobID: `CheckRun.databaseID` of a run whose `workflow` is not nil.
    /// - Throws: `GitHubError.logsUnavailable` when the job has no log: it has
    ///   not started, was skipped, the log expired, or the ID is not an
    ///   Actions job.
    public func jobLogs(repository: RepositoryRef, jobID: Int) async throws -> String {
        do {
            let data = try await get("/repos/\(repository.owner)/\(repository.name)/actions/jobs/\(jobID)/logs")
            // The log starts with a byte order mark.
            return String(String(decoding: data, as: UTF8.self).trimmingPrefix("\u{FEFF}"))
        } catch GitHubError.http(status: 404, _), GitHubError.http(status: 410, _) {
            throw GitHubError.logsUnavailable
        }
    }
}

// MARK: Response shapes

struct RESTUser: Decodable, Sendable {
    let id: Int
    let login: String
    let name: String?
    let avatar_url: URL
    let bio: String?
    let company: String?
    let location: String?
    let email: String?
    let html_url: URL
}

struct OrganizationsData: Decodable, Sendable {
    struct Viewer: Decodable, Sendable { let organizations: Connection<Organization> }
    struct Organization: Decodable, Sendable {
        let login: String
        let name: String?
        let avatarUrl: URL
        let viewerCanAdminister: Bool
    }
    let viewer: Viewer
}

extension ViewerProfile {
    init(user: RESTUser, organizations: OrganizationsData) {
        self.init(
            login: user.login, name: user.name, avatarURL: user.avatar_url, bio: user.bio,
            company: user.company, location: user.location, email: user.email, profileURL: user.html_url,
            organizations: organizations.viewer.organizations.nodes.map {
                Account(
                    kind: .organization, login: $0.login, name: $0.name, avatarURL: $0.avatarUrl,
                    canAdminister: $0.viewerCanAdminister
                )
            }
        )
    }
}

struct SearchData<Node: Decodable & Sendable>: Decodable, Sendable {
    let search: Connection<Node>
}

struct NodeID: Decodable, Sendable {
    let id: String
}

/// A pull request a search found.
public struct PullRequestHit: Sendable, Hashable {
    public let id: String
    /// Whether the viewer can push to the pull request's repository.
    public let canPush: Bool

    public init(id: String, canPush: Bool) {
        self.id = id
        self.canPush = canPush
    }
}

extension PullRequestHit: Decodable {
    private enum CodingKeys: String, CodingKey { case id, repository }
    private struct Repository: Decodable { let viewerPermission: RepositoryPermission? }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        canPush = try container.decodeIfPresent(Repository.self, forKey: .repository)?.viewerPermission?.canPush ?? false
    }
}

/// A pull request decoded from a query, before `settlingChecks` sets its final `checkState`.
struct LoadedPullRequest: Decodable, Sendable {
    private enum CodingKeys: String, CodingKey { case mergeStateStatus }

    let pullRequest: PullRequest
    /// Whether GitHub's merge state proves that every required check passed. False while GitHub
    /// is still computing the merge state, and when the state reports another problem, such as
    /// conflicts, that can hide a missing check.
    private let meetsRequirements: Bool

    init(from decoder: any Decoder) throws {
        pullRequest = try PullRequest(from: decoder)
        // Decodes the state as a string, so the whole list still decodes when GitHub adds a new merge state.
        let mergeState = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .mergeStateStatus)
        meetsRequirements = [.clean, .hasHooks, .unstable].contains(mergeState.flatMap(MergeStateStatus.init))
    }

    /// Whether Hermes has to query the required checks to set `checkState`. GitHub's rollup fails
    /// even when the failed check is optional, and passes even when a required check is missing.
    var needsSettling: Bool {
        switch pullRequest.checkState {
        case .failed: true
        case .passed, nil: !meetsRequirements && pullRequest.state == .open
        case .pending, .optionalFailed, .missing: false
        }
    }
}

/// The state of a pull request's required checks on its head commit.
struct RequiredChecks: Decodable, Sendable {
    private struct Context: Decodable {
        let isRequired: Bool
        let check: Check

        private enum CodingKeys: String, CodingKey { case isRequired }

        init(from decoder: any Decoder) throws {
            isRequired = try decoder.container(keyedBy: CodingKeys.self).decode(Bool.self, forKey: .isRequired)
            check = try Check(from: decoder)
        }
    }
    private struct HeadCommit: Decodable {
        struct Commit: Decodable {
            struct Rollup: Decodable { let contexts: Connection<Context> }
            let statusCheckRollup: Rollup?
        }
        let commit: Commit
    }
    private struct Repository: Decodable { let ref: BranchRules? }
    private enum CodingKeys: String, CodingKey { case commits, repository }

    /// The outcomes of the required checks that reported.
    let outcomes: [Check.Outcome]
    /// Whether a required check is missing. False when the commit has more checks than the query
    /// read, because the required check may be among the unread ones.
    let isMissingOne: Bool

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let contexts = try container.decode(Connection<HeadCommit>.self, forKey: .commits)
            .nodes.last?.commit.statusCheckRollup?.contexts
        let reported = contexts?.nodes ?? []
        let required = try container.decode(Repository.self, forKey: .repository).ref?.requiredChecks ?? []

        outcomes = reported.filter(\.isRequired).map(\.check.outcome)
        isMissingOne = contexts?.nextCursor == nil && !Check.missing(required: required, from: reported.map(\.check)).isEmpty
    }
}

struct NodesData: Decodable, Sendable {
    let nodes: [LoadedPullRequest]
}

struct OwnerData: Decodable, Sendable {
    struct Listing: Decodable, Sendable {
        let id: String
        /// Nil when GitHub does not say, which Hermes treats as read only.
        let viewerPermission: RepositoryPermission?
    }
    struct Owner: Decodable, Sendable { let repositories: Connection<Listing> }
    let repositoryOwner: Owner
}

struct RepositoryNodes: Decodable, Sendable {
    let nodes: [Repository]
}

struct RepositoryData<Fields: Decodable & Sendable>: Decodable, Sendable {
    let repository: Fields
}

struct PullRequestField<Value: Decodable & Sendable>: Decodable, Sendable {
    let pullRequest: Value
}

struct PageField<Node: Decodable & Sendable>: Decodable, Sendable {
    let page: Connection<Node>
}

/// The first page of a pull request's detail, with where each list that can
/// have more pages continues. A cursor is nil when its list is complete.
struct PullRequestDetailPage: Decodable, Sendable {
    let detail: PullRequestDetail
    let commentsCursor: String?
    let reviewsCursor: String?
    let reviewThreadsCursor: String?

    private enum CodingKeys: String, CodingKey { case comments, reviews, reviewThreads }
    private struct Ignored: Decodable, Sendable { init(from decoder: any Decoder) {} }

    init(from decoder: any Decoder) throws {
        detail = try PullRequestDetail(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        commentsCursor = try container.decode(Connection<Ignored>.self, forKey: .comments).nextCursor
        reviewsCursor = try container.decode(Connection<Ignored>.self, forKey: .reviews).nextCursor
        reviewThreadsCursor = try container.decode(Connection<Ignored>.self, forKey: .reviewThreads).nextCursor
    }
}

/// A repository's fields and one page of its issues, from the same object.
struct IssuesField: Decodable, Sendable {
    let repository: Repository
    let issues: Connection<Issue>

    private enum CodingKeys: String, CodingKey { case issues }

    init(from decoder: any Decoder) throws {
        repository = try Repository(from: decoder)
        issues = try decoder.container(keyedBy: CodingKeys.self).decode(Connection<Issue>.self, forKey: .issues)
    }
}

struct IssueField: Decodable, Sendable {
    let issue: IssueDetail
    /// Every comment, not only the ones loaded.
    let commentCount: Int

    private enum CodingKeys: String, CodingKey { case issue }
    private struct Counted: Decodable {
        struct Count: Decodable { let totalCount: Int }
        let comments: Count
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        issue = try container.decode(IssueDetail.self, forKey: .issue)
        commentCount = try container.decode(Counted.self, forKey: .issue).comments.totalCount
    }
}

struct ChecksField: Decodable, Sendable {
    struct Commit: Decodable, Sendable {
        struct Rollup: Decodable, Sendable { let contexts: Connection<Check> }

        struct Suite: Decodable, Sendable {
            struct WorkflowRun: Decodable, Sendable {
                struct Workflow: Decodable, Sendable { let name: String }
                let databaseId: Int
                let workflow: Workflow
            }
            let conclusion: CheckRun.Conclusion?
            let workflowRun: WorkflowRun?

            /// The workflow run, when it waits for approval. Such a suite has finished with
            /// "action required" and has no check runs until someone approves it.
            var awaitingApproval: CheckRun.Workflow? { conclusion == .actionRequired ? workflow : nil }

            private var workflow: CheckRun.Workflow? {
                workflowRun.map { CheckRun.Workflow(name: $0.workflow.name, runID: $0.databaseId) }
            }

            /// Returns each workflow's latest run, by run ID, if that run failed to start.
            /// Ignores a failed run when the same workflow has a later one.
            static func failedToStart(_ suites: [Suite]) -> [CheckRun.Workflow] {
                let runs = suites.compactMap { suite in suite.workflow.map { (workflow: $0, conclusion: suite.conclusion) } }
                let latest = Dictionary(grouping: runs, by: \.workflow.name).compactMapValues { $0.max { $0.workflow.runID < $1.workflow.runID } }
                return latest.values.filter { $0.conclusion == .startupFailure }.map(\.workflow).sorted { $0.name < $1.name }
            }
        }

        let statusCheckRollup: Rollup?
        /// Nil on pages after the first, which skip it.
        let checkSuites: Connection<Suite>?
    }
    let object: Commit?
}
