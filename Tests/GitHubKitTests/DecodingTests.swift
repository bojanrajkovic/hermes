import Foundation
import Testing
@testable import GitHubKit

/// Loads a response captured from the GitHub API.
func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

func graphQLFixture<T: Decodable>(_ name: String, as type: T.Type) throws -> T {
    try GitHubClient.decodeGraphQL(type, from: fixture(name), rateLimitReset: .distantFuture)
}

@Suite struct DecodingTests {
    @Test func viewerPutsThePersonalAccountFirstThenOrganizationsByLogin() throws {
        let profile = ViewerProfile(
            user: try GitHubClient.decode(RESTUser.self, from: fixture("viewer")),
            organizations: try graphQLFixture("organizations", as: OrganizationsData.self)
        )

        #expect(profile.login == "bojanrajkovic")
        #expect(profile.profileURL.absoluteString == "https://github.com/bojanrajkovic")
        #expect(profile.location == "Boston MSA")
        #expect(profile.organizations.count == 1)
        #expect(profile.accounts.first?.kind == .personal)
        #expect(profile.accounts.map(\.login) == ["bojanrajkovic", "Freenode-Csharp"])
        #expect(profile.accounts.map(\.canAdminister) == [false, true])
    }

    @Test func viewerFindsAnAccountByLoginIgnoringCase() throws {
        let profile = ViewerProfile(
            user: try GitHubClient.decode(RESTUser.self, from: fixture("viewer")),
            organizations: try graphQLFixture("organizations", as: OrganizationsData.self)
        )

        #expect(profile.account("freenode-csharp")?.kind == .organization)
        #expect(profile.account("BojanRajkovic")?.kind == .personal)
        #expect(profile.account("an-organization-the-viewer-left") == nil)
        #expect(profile.account(nil) == nil)
    }

    @Test func pullRequestsDecodeStackAuthorAndRollup() throws {
        let pullRequests = try graphQLFixture("pull_requests", as: SearchData<PullRequest>.self).search.nodes
        #expect(pullRequests.map(\.number) == [96, 95, 94, 91, 27])

        let top = try #require(pullRequests.first)
        #expect(top.id == "PR_kwDOVkPx6c8AAAABOQYQvg")
        #expect(top.repository == RepositoryRef(owner: "bojanrajkovic", name: "airway"))
        #expect(top.author == User(
            login: "bojanrajkovic",
            avatarURL: URL(string: "https://avatars.githubusercontent.com/u/110747?v=4")!,
            isBot: false
        ))
        #expect(top.headRefName == "query-results")
        #expect(top.baseRefName == "query-links")
        #expect(top.headOID == "dcd01fd72064f966f24dd1197cf5a273b8b132f8")
        #expect(top.createdAt == Date(timeIntervalSince1970: 1_794_358_445))
        #expect(top.reviewDecision == nil)
        #expect(top.additions == 224)
        #expect(top.deletions == 1)
        #expect(top.changedFileCount == 6)
        #expect(top.mergeable == .mergeable)
        #expect(top.checkState == .passed)
        #expect(top.stack == StackEntry(
            stackID: "PRS_kwDOVkPx6c4AMxgs", stackNumber: 97, size: 3, baseRefName: "main", position: 3
        ))
        #expect(top.closingIssues == [
            ItemKey(repository: top.repository, number: 6),
            // An issue in another repository can have the same number.
            ItemKey(repository: RepositoryRef(owner: "octo", name: "tools"), number: 6),
        ])
        #expect(top.autoMergeMethod == .squash)
        #expect(top.requestedReviewers == [.user(login: "alice"), .team(organization: "acme", slug: "reviewers")])
        #expect(top.viewerReviewedCommit == "abc123")

        let releaseBot = pullRequests[3]
        #expect(releaseBot.author?.isBot == true)
        #expect(releaseBot.stack == nil)
        #expect(releaseBot.autoMergeMethod == nil)
        #expect(releaseBot.requestedReviewers.isEmpty)
        #expect(releaseBot.viewerReviewedCommit == nil)
        #expect(!releaseBot.labels.isEmpty)

        #expect(pullRequests[4].checkState == .failed)
    }

    @Test func repositoriesDecodeOpenCounts() throws {
        let repositories = try graphQLFixture("repositories", as: RepositoryOwnerFixture.self).repositoryOwner.repositories.nodes

        #expect(repositories.count == 4)
        #expect(repositories[0].ref == RepositoryRef(owner: "bojanrajkovic", name: "hermes"))
        #expect(repositories[0].isPrivate)
        #expect(repositories[0].openIssueCount == 0)
        #expect(repositories.contains { $0.openIssueCount > 0 })
    }

    @Test(arguments: [
        (#"{"id": "PR_1", "repository": {"viewerPermission": "WRITE"}}"#, true),
        (#"{"id": "PR_1", "repository": {"viewerPermission": "MAINTAIN"}}"#, true),
        (#"{"id": "PR_1", "repository": {"viewerPermission": "ADMIN"}}"#, true),
        (#"{"id": "PR_1", "repository": {"viewerPermission": "TRIAGE"}}"#, false),
        (#"{"id": "PR_1", "repository": {"viewerPermission": "READ"}}"#, false),
        (#"{"id": "PR_1", "repository": {"viewerPermission": null}}"#, false),
    ])
    func searchHitsKnowWhetherTheViewerCanPush(json: String, canPush: Bool) throws {
        let hit = try JSONDecoder().decode(PullRequestHit.self, from: Data(json.utf8))

        #expect(hit == PullRequestHit(id: "PR_1", canPush: canPush))
    }

    @Test func issuesDecodePageAndLinkedPullRequests() throws {
        let field = try graphQLFixture("issues", as: RepositoryData<IssuesField>.self).repository
        let page = field.issues

        // The repository's count comes from the same `issues` connection as the page.
        #expect(field.repository.openIssueCount == 59)
        #expect(page.totalCount == 59)
        #expect(page.pageInfo?.hasNextPage == true)
        #expect(page.pageInfo?.endCursor != nil)

        let issue = try #require(page.nodes.first { $0.number == 6 })
        #expect(issue.state == .open)
        #expect(issue.url.absoluteString == "https://github.com/bojanrajkovic/airway/issues/6")
        #expect(issue.linkedPullRequests == [
            LinkedPullRequest(
                repository: RepositoryRef(owner: "bojanrajkovic", name: "airway"), number: 96,
                title: "feat(contract): define query results and the agent row cap", state: .open, headRefName: "query-results"
            ),
            // A pull request in another repository can have the same number.
            LinkedPullRequest(
                repository: RepositoryRef(owner: "octo", name: "tools"), number: 96, title: "Read the query contract",
                state: .merged, headRefName: "contract"
            ),
        ])
    }

    @Test func issueDetailDecodesBodyAndComments() throws {
        let detail = try graphQLFixture("issue_detail", as: RepositoryData<IssueField>.self).repository.issue

        #expect(detail.body.count == 3276)
        #expect(detail.reactions == [ReactionGroup(kind: .hooray, count: 4, viewerHasReacted: false)])
        #expect(detail.comments.isEmpty)
    }

    @Test func revisionCountsOnlyViewedFilesAsViewed() throws {
        let page = try graphQLFixture(
            "pull_request_revision", as: RepositoryData<PullRequestField<PullRequestRevisionPage>>.self
        ).repository.pullRequest

        #expect(page.revision.headOID == "4f2c9a1e0b7d3c58e6a9f1b2d4c7e8a0b3f5d6c9")
        // DISMISSED means the file changed after it was viewed, so it counts as unviewed.
        #expect(page.revision.viewedPaths == ["Sources/App/Viewed.swift"])
        #expect(page.files?.nextCursor == "Mw")
    }

    @Test func pullRequestDetailDecodesReviewsCommitsAndThreads() throws {
        let detail = try graphQLFixture(
            "pull_request_detail", as: RepositoryData<PullRequestField<PullRequestDetail>>.self
        ).repository.pullRequest

        #expect(detail.id == "PR_kwDOVkPx6c8AAAABOQYNoQ")
        #expect(detail.body.count == 1924)
        #expect(detail.commits.count == 9)
        #expect(detail.commits.allSatisfy { $0.oid.count == 40 && !$0.headline.isEmpty })
        #expect(detail.requestedReviewers.isEmpty)

        let review = try #require(detail.reviews.first)
        #expect(review.state == .commented)
        #expect(review.author?.login == "bojanrajkovic")
        #expect(review.submittedAt != nil)

        let thread = try #require(detail.reviewThreads.first)
        #expect(thread.path == "packages/contract/src/query/spec.ts")
        #expect(thread.line == 28)
        #expect(thread.diffSide == .right)
        #expect(thread.startDiffSide == nil)
        #expect(thread.isResolved)
        #expect(!thread.isOutdated)
        #expect(thread.comments.count == 1)
        #expect(thread.comments[0].author?.login == "bojanrajkovic")
    }

    @Test func reactionsDecodeWithoutTheKindsNobodyUsed() throws {
        let detail = try graphQLFixture(
            "pull_request_detail", as: RepositoryData<PullRequestField<PullRequestDetail>>.self
        ).repository.pullRequest

        #expect(detail.reactions == [
            ReactionGroup(kind: .thumbsUp, count: 3, viewerHasReacted: true),
            ReactionGroup(kind: .eyes, count: 1, viewerHasReacted: false),
        ])
        #expect(detail.reviews.first?.reactions == [ReactionGroup(kind: .heart, count: 2, viewerHasReacted: false)])
        #expect(detail.reviewThreads.first?.comments.first?.reactions == [
            ReactionGroup(kind: .rocket, count: 1, viewerHasReacted: true),
        ])
    }

    @Test func outdatedThreadsHaveNoLine() throws {
        let detail = try graphQLFixture(
            "pull_request_detail_outdated", as: RepositoryData<PullRequestField<PullRequestDetail>>.self
        ).repository.pullRequest

        #expect(detail.reviewThreads.count == 3)
        #expect(detail.reviewThreads.allSatisfy { $0.isOutdated && $0.line == nil })
    }

    @Test func checkRunsDecodeTheirWorkflow() throws {
        let checks = try #require(
            try graphQLFixture("checks", as: RepositoryData<ChecksField>.self)
                .repository.object?.statusCheckRollup?.contexts.nodes
        )

        #expect(checks.count == 2)
        guard case .run(let run) = checks[0] else {
            Issue.record("Expected a check run")
            return
        }
        #expect(run.databaseID == 130_274_795_380)
        #expect(run.name == "Lint and test")
        #expect(run.status == .completed)
        #expect(run.conclusion == .success)
        #expect(run.appName == "GitHub Actions")
        #expect(run.workflow == CheckRun.Workflow(name: "CI", runID: 42_944_768_580))
        #expect(run.startedAt != nil)
        #expect(checks[0].id == "run-130274795380")
        #expect(checks[0].outcome == .passed)
    }

    /// A run waiting for approval is a suite that concluded "action required" with no jobs. A
    /// suite from another app has no workflow run, so there's nothing to approve.
    @Test func onlyWorkflowRunsThatNeedActionAwaitApproval() throws {
        let suites = try #require(
            try graphQLFixture("checks", as: RepositoryData<ChecksField>.self).repository.object?.checkSuites?.nodes
        )

        #expect(suites.compactMap(\.awaitingApproval) == [CheckRun.Workflow(name: "Lint", runID: 44_657_416_107)])
    }

    /// `failedToStart` ignores a failed run when the same workflow has a later run, even an
    /// unfinished one. The suites are deliberately out of order.
    @Test func onlyAWorkflowsLatestRunCountsAsFailedToStart() throws {
        func suite(_ workflow: String, run: Int, _ conclusion: String?) -> String {
            let conclusion = conclusion.map { #""\#($0)""# } ?? "null"
            return #"{"conclusion": \#(conclusion), "workflowRun": {"databaseId": \#(run), "workflow": {"name": "\#(workflow)"}}}"#
        }
        let json = [
            suite("Title", run: 9, "STARTUP_FAILURE"), suite("Title", run: 3, "STARTUP_FAILURE"),
            suite("Fixed", run: 5, "SUCCESS"), suite("Fixed", run: 4, "STARTUP_FAILURE"),
            suite("Running", run: 6, "STARTUP_FAILURE"), suite("Running", run: 7, nil),
            suite("Broke", run: 2, "SUCCESS"), suite("Broke", run: 8, "STARTUP_FAILURE"),
            #"{"conclusion": "STARTUP_FAILURE", "workflowRun": null}"#,
        ].joined(separator: ",")
        let suites = try JSONDecoder().decode([ChecksField.Commit.Suite].self, from: Data("[\(json)]".utf8))

        #expect(ChecksField.Commit.Suite.failedToStart(suites) == [
            CheckRun.Workflow(name: "Broke", runID: 8), CheckRun.Workflow(name: "Title", runID: 9),
        ])
    }

    // No repository at hand reports legacy statuses, so this response is written by hand.
    @Test func statusContextsAndThirdPartyRunsDecode() throws {
        let json = """
            [
              {"__typename": "StatusContext", "context": "ci/build", "state": "ERROR",
               "targetUrl": "https://ci.example.com/1", "description": "Build errored"},
              {"__typename": "CheckRun", "databaseId": 7, "name": "lint", "status": "QUEUED", "conclusion": null,
               "startedAt": null, "completedAt": null, "detailsUrl": null,
               "checkSuite": {"app": {"name": "Linter"}, "workflowRun": null}}
            ]
            """
        let checks = try GitHubClient.decode([Check].self, from: Data(json.utf8))

        #expect(checks[0] == .status(StatusContext(
            context: "ci/build", state: .error,
            targetURL: URL(string: "https://ci.example.com/1"), description: "Build errored"
        )))
        #expect(checks[0].outcome == .failed)
        #expect(checks[0].id == "status-ci/build")

        guard case .run(let run) = checks[1] else {
            Issue.record("Expected a check run")
            return
        }
        #expect(run.workflow == nil)
        #expect(checks[1].outcome == .pending)
    }

    @Test(arguments: [
        (CheckRun.Conclusion.success, Check.Outcome.passed),
        (.neutral, .skipped),
        (.skipped, .skipped),
        (.failure, .failed),
        (.cancelled, .failed),
        (.timedOut, .failed),
        (.actionRequired, .failed),
    ])
    func completedRunOutcome(conclusion: CheckRun.Conclusion, outcome: Check.Outcome) {
        let run = CheckRun(
            databaseID: 1, name: "job", status: .completed, conclusion: conclusion, startedAt: nil,
            completedAt: nil, detailsURL: nil, appName: nil, workflow: nil
        )
        #expect(Check.run(run).outcome == outcome)
    }
}

@Suite struct ResponseTests {
    private func response(_ status: Int, _ headers: [String: String] = [:]) -> HTTPURLResponse {
        HTTPURLResponse(
            url: URL(string: "https://api.github.com/x")!, statusCode: status, httpVersion: nil, headerFields: headers
        )!
    }

    private let now = Date(timeIntervalSince1970: 1_000)

    @Test func successIsNotAnError() {
        #expect(GitHubClient.error(for: response(200), body: Data(), now: now) == nil)
        #expect(GitHubClient.error(for: response(204), body: Data(), now: now) == nil)
    }

    @Test func httpErrorCarriesGitHubsMessage() {
        let body = Data(#"{"message": "Not Found", "status": "404"}"#.utf8)
        #expect(GitHubClient.error(for: response(404), body: body, now: now) == .http(status: 404, message: "Not Found"))
        #expect(GitHubClient.error(for: response(502), body: Data("<html>".utf8), now: now) == .http(status: 502, message: ""))
    }

    @Test func aRefusedStackMergeReportsTheReasonFromDetails() {
        let draft = Data(#"{"status":"failed","details":{"message":"Pull request is in draft."}}"#.utf8)
        #expect(GitHubClient.error(for: response(400), body: draft, now: now) == .http(status: 400, message: "Pull request is in draft."))

        let running = Data("""
            {"status":"pending","details":{"message":"A merge request already exists for this pull request.",\
            "uuid":"1b575a6c-8d42-4906-ab5d-d7122de50b7f","merge_method":"rebase","merge_action":"default",\
            "expected_head_sha":"cf0069b62a7fce3626d68b530e5d7802f8c8bd59","bypass_rules":false}}
            """.utf8)
        #expect(
            GitHubClient.error(for: response(409), body: running, now: now)
                == .http(status: 409, message: "A merge request already exists for this pull request.")
        )
    }

    @Test func primaryRateLimitReportsTheResetTime() {
        let limited = response(403, ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "5000"])
        #expect(
            GitHubClient.error(for: limited, body: Data(), now: now)
                == .rateLimited(resetAt: Date(timeIntervalSince1970: 5_000))
        )
    }

    @Test func secondaryRateLimitReportsRetryAfter() {
        let limited = response(429, ["retry-after": "30"])
        #expect(
            GitHubClient.error(for: limited, body: Data(), now: now)
                == .rateLimited(resetAt: Date(timeIntervalSince1970: 1_030))
        )
    }

    @Test func forbiddenWithQuotaLeftIsAPlainHTTPError() {
        let forbidden = response(403, ["x-ratelimit-remaining": "4000", "x-ratelimit-reset": "5000"])
        #expect(GitHubClient.error(for: forbidden, body: Data(), now: now) == .http(status: 403, message: ""))
    }

    @Test func graphQLErrorsWinOverPartialData() {
        let body = Data("""
            {"data": {"repository": null},
             "errors": [{"type": "NOT_FOUND", "path": ["repository"], "message": "Could not resolve to a Repository"}]}
            """.utf8)
        #expect(throws: GitHubError.graphQL([
            GraphQLError(message: "Could not resolve to a Repository", type: "NOT_FOUND"),
        ])) {
            try GitHubClient.decodeGraphQL(RepositoryData<IssueField>.self, from: body, rateLimitReset: now)
        }
    }

    @Test func graphQLRateLimitErrorBecomesRateLimited() {
        let body = Data(#"{"errors": [{"type": "RATE_LIMITED", "message": "API rate limit exceeded"}]}"#.utf8)
        #expect(throws: GitHubError.rateLimited(resetAt: now)) {
            try GitHubClient.decodeGraphQL(SearchData<PullRequest>.self, from: body, rateLimitReset: now)
        }
    }

    @Test func unexpectedShapeIsADecodingError() {
        #expect {
            try GitHubClient.decodeGraphQL(SearchData<PullRequest>.self, from: Data(#"{"data": {}}"#.utf8), rateLimitReset: now)
        } throws: { error in
            if case GitHubError.decoding = error { true } else { false }
        }
    }
}

/// GitHub's answers to a request to merge a stack, and to the polls that follow it.
@Suite struct StackMergeStateTests {
    private func state(_ json: String) throws -> StackMergeState {
        try GitHubClient.decode(StackMergeState.self, from: Data(json.utf8))
    }

    @Test func aPendingMergeIncludesTheIDToPollWith() throws {
        let pending = try state("""
            {"status":"pending","details":{"message":"Merge request enqueued.","uuid":"b4560615-89bd-4a8a-8a93-804cc24646be",\
            "merge_method":"squash","merge_action":"default","expected_head_sha":"cf0069b62a7fce3626d68b530e5d7802f8c8bd59",\
            "bypass_rules":false}}
            """)
        #expect(pending == .pending(id: "b4560615-89bd-4a8a-8a93-804cc24646be"))
    }

    @Test func aFailedMergeIncludesGitHubsReason() throws {
        let failed = try state(
            #"{"status":"failed","details":{"message":"Pull request must be open and not in draft mode in order to be merged."}}"#
        )
        #expect(failed == .failed(reason: "Pull request must be open and not in draft mode in order to be merged."))
    }

    @Test func aMergedOrQueuedStackIsFinished() throws {
        let merged = #"{"status":"merged","details":{"message":"Pull request was merged.","sha":"6dcb09b5b57875f334f61aebed695e2e4193db5e"}}"#
        #expect(try state(merged) == .merged)
        #expect(try state(#"{"status":"enqueued","details":{"message":"Pull request was added to the merge queue."}}"#) == .enqueued)
        // A finished merge decodes without `details`.
        #expect(try state(#"{"status":"merged"}"#) == .merged)
    }

    @Test func aPendingMergeWithoutAnIDIsADecodingError() {
        #expect {
            try state(#"{"status":"pending","details":{"message":"Merge request is in progress."}}"#)
        } throws: { error in
            if case GitHubError.decoding = error { true } else { false }
        }
    }
}

/// The shape of the `repositories` fixture: a page of repositories with their counts.
struct RepositoryOwnerFixture: Decodable {
    struct Owner: Decodable { let repositories: Connection<Repository> }
    let repositoryOwner: Owner
}
