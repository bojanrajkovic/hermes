import Foundation
import os
import Testing
@testable import GitHubKit

/// Answers every request of a `URLSession` from `respond`, and records the requests.
final class StubProtocol: URLProtocol {
    struct Response: Sendable {
        var status = 200
        var body = ""
        var headers: [String: String] = [:]
    }

    struct Recorded: Sendable {
        let method: String
        let path: String
        let query: String?
        let authorization: String?
        let body: String
        let cachePolicy: URLRequest.CachePolicy
    }

    static let respond = OSAllocatedUnfairLock<@Sendable (Recorded) -> Response>(initialState: { _ in Response() })
    static let requests = OSAllocatedUnfairLock<[Recorded]>(initialState: [])

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        // URLSession hands a protocol the body as a stream.
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let recorded = Recorded(
            method: request.httpMethod ?? "GET",
            path: request.url!.path,
            query: request.url!.query,
            authorization: request.value(forHTTPHeaderField: "Authorization"),
            body: String(decoding: body, as: UTF8.self),
            cachePolicy: request.cachePolicy
        )
        Self.requests.withLock { $0.append(recorded) }

        let response = Self.respond.withLock { $0 }(recorded)
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: nil, headerFields: response.headers)!,
            cacheStoragePolicy: .notAllowed
        )
        client?.urlProtocol(self, didLoad: Data(response.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Counts how often the client asks for a token, and hands out `token-1`, `token-2`, ...
actor TokenCounter {
    private(set) var reads = 0

    func next() async -> String {
        reads += 1
        // Long enough for concurrent callers to pile up behind the first read.
        try? await Task.sleep(for: .milliseconds(50))
        return "token-\(reads)"
    }
}

// Serialized: the tests share `StubProtocol`'s static state.
@Suite(.serialized) struct ClientTests {
    private let repository = RepositoryRef(owner: "o", name: "r")

    private func client(
        tokens: TokenCounter = TokenCounter(), respond: @escaping @Sendable (StubProtocol.Recorded) -> StubProtocol.Response
    ) -> GitHubClient {
        StubProtocol.requests.withLock { $0 = [] }
        StubProtocol.respond.withLock { $0 = respond }
        return GitHubClient(session: StubProtocol.session(), token: { await tokens.next() })
    }

    private func checksPage(run id: Int, endCursor: String?) -> String {
        let next = endCursor.map { #""\#($0)""# } ?? "null"
        return """
            {"data": {"repository": {"object": {"statusCheckRollup": {"contexts": {
              "pageInfo": {"hasNextPage": \(endCursor != nil), "endCursor": \(next)},
              "nodes": [{"__typename": "CheckRun", "databaseId": \(id), "name": "job", "status": "QUEUED",
                         "checkSuite": {"app": null, "workflowRun": null}}]
            }}}}}}
            """
    }

    @Test func paginationFollowsTheCursorToTheLastPage() async throws {
        let client = client { [checksPage] request in
            if request.body.contains(#""after":"c1""#) { return .init(body: checksPage(2, "c2")) }
            if request.body.contains(#""after":"c2""#) { return .init(body: checksPage(3, nil)) }
            return .init(body: checksPage(1, "c1"))
        }

        let checks = try await client.checks(repository: repository, commitOID: "abc")

        #expect(checks.checks.map(\.id) == ["run-1", "run-2", "run-3"])
        // Only the first page asks for the check suites.
        #expect(StubProtocol.requests.withLock { $0.map { $0.body.contains(#""paging":true"#) } } == [false, true, true])
    }

    /// Stubs the responses for `pullRequestIDs(matching:)` and `pullRequests(ids:)`: a search
    /// that returns `PR_0` to `PR_24` over two pages, and the fields of each requested ID.
    private func pullRequestList() throws -> @Sendable (StubProtocol.Recorded) -> StubProtocol.Response {
        let json = try JSONSerialization.jsonObject(with: fixture("pull_requests")) as? [String: [String: [String: Any]]]
        let template = try #require((json?["data"]?["search"]?["nodes"] as? [[String: Any]])?.first)
        let nodeTemplate = String(decoding: try JSONSerialization.data(withJSONObject: template), as: UTF8.self)
            .replacingOccurrences(of: template["id"] as! String, with: "ID")

        return { request in
            func searchPage(_ range: ClosedRange<Int>, endCursor: String?) -> StubProtocol.Response {
                let nodes = range.map { #"{"id": "PR_\#($0)"}"# }.joined(separator: ",")
                let next = endCursor.map { #""\#($0)""# } ?? "null"
                return .init(body: """
                    {"data": {"search": {"pageInfo": {"hasNextPage": \(endCursor != nil), "endCursor": \(next)}, "nodes": [\(nodes)]}}}
                    """)
            }
            guard request.body.contains("nodes(ids:") else {
                // The second page repeats PR_12, as when the results shift between requests.
                return request.body.contains(#""after":"c1""#) ? searchPage(12...24, endCursor: nil) : searchPage(0...12, endCursor: "c1")
            }
            // The first request finishes last.
            if request.body.contains(#""PR_0""#) { Thread.sleep(forTimeInterval: 0.1) }
            let nodes = request.body.matches(of: /"(PR_\d+)"/)
                .map { nodeTemplate.replacingOccurrences(of: "ID", with: $0.1) }
            return .init(body: #"{"data": {"nodes": [\#(nodes.joined(separator: ","))]}}"#)
        }
    }

    @Test func pullRequestsLoadByIDInSearchOrderWithoutRepeats() async throws {
        let client = client(respond: try pullRequestList())

        let pullRequests = try await client.pullRequests(ids: client.pullRequestIDs(matching: PullRequestSearch.open(owner: "o")))

        #expect(pullRequests.map(\.id) == (0...24).map { "PR_\($0)" })
        #expect(pullRequests.first?.title == "feat(contract): define query results and the agent row cap")
        // Two search pages, then 25 pull requests 10 to a request.
        #expect(StubProtocol.requests.withLock { $0.count } == 5)
    }

    @Test func severalSearchesGoOutAsOneRequestAndALongOneRunsAgainAlone() async throws {
        let client = client { request in
            func page(_ ids: [String], more: Bool = false) -> String {
                let nodes = ids.map { #"{"id": "\#($0)"}"# }.joined(separator: ",")
                return #"{"pageInfo": {"hasNextPage": \#(more), "endCursor": \#(more ? #""c1""# : "null")}, "nodes": [\#(nodes)]}"#
            }
            if request.body.contains("s0: search") {
                return .init(body: #"{"data": {"s0": \#(page(["PR_1"])), "s1": \#(page(["PR_2"], more: true))}}"#)
            }
            let ids = request.body.contains(#""after":"c1""#) ? ["PR_3"] : ["PR_2"]
            return .init(body: #"{"data": {"search": \#(page(ids, more: ids == ["PR_2"]))}}"#)
        }

        let hits = try await client.pullRequestHits(matchingEach: ["first", "second"])

        #expect(hits.map { $0.map(\.id) } == [["PR_1"], ["PR_2", "PR_3"]])
        let bodies = StubProtocol.requests.withLock { $0.map(\.body) }
        #expect(bodies.count == 3)
        #expect(bodies[0].contains(#""q0":"first""#) && bodies[0].contains(#""q1":"second""#))
    }

    @Test func failedChecksAreAskedAboutAgainAndCountOnlyWhenRequired() async throws {
        let json = try JSONSerialization.jsonObject(with: fixture("pull_requests")) as? [String: [String: [String: Any]]]
        let failed = try #require((json?["data"]?["search"]?["nodes"] as? [[String: Any]])?[4])
        let node = String(decoding: try JSONSerialization.data(withJSONObject: failed), as: UTF8.self)
        let id = try #require(failed["id"] as? String)
        let client = client { request in
            guard request.body.contains("isRequired(pullRequestId: $p0)") else { return .init(body: #"{"data": {"nodes": [\#(node)]}}"#) }
            return .init(body: """
                {"data": {"p0": {"repository": {"ref": null}, "commits": {"nodes": [{"commit": {"statusCheckRollup": {"contexts": {"nodes": [
                  {"__typename": "CheckRun", "databaseId": 1, "name": "test", "status": "COMPLETED", "conclusion": "SUCCESS",
                   "checkSuite": {"app": null}, "isRequired": true},
                  {"__typename": "StatusContext", "context": "coverage", "state": "FAILURE", "isRequired": false}
                ]}}}}]}}}}
                """)
        }

        let pullRequests = try await client.pullRequests(ids: [id])

        #expect(pullRequests.map(\.checkState) == [.optionalFailed])
        #expect(StubProtocol.requests.withLock { $0.last?.body.contains(#""p0":"\#(id)""#) } == true)
    }

    /// Returns a stub that responds with one pull request whose checks passed, and then with the
    /// checks that its branch requires.
    private func passedPullRequest(
        mergeState: String, hasMoreChecks: Bool = false
    ) throws -> @Sendable (StubProtocol.Recorded) -> StubProtocol.Response {
        let json = try JSONSerialization.jsonObject(with: fixture("pull_requests")) as? [String: [String: [String: Any]]]
        var passed = try #require((json?["data"]?["search"]?["nodes"] as? [[String: Any]])?.first)
        passed["id"] = "PR_1"
        passed["__typename"] = "PullRequest"
        passed["mergeStateStatus"] = mergeState
        passed["commits"] = ["nodes": [["commit": ["statusCheckRollup": ["state": "SUCCESS"]]]]]
        let node = String(decoding: try JSONSerialization.data(withJSONObject: passed), as: UTF8.self)
        return { request in
            if request.body.contains("issueOrPullRequest") {
                return .init(body: #"{"data": {"repository": {"issueOrPullRequest": \#(node)}}}"#)
            }
            guard request.body.contains("isRequired(pullRequestId: $p0)") else { return .init(body: #"{"data": {"nodes": [\#(node)]}}"#) }
            return .init(body: """
                {"data": {"p0": {
                  "repository": {"ref": {"refUpdateRule": null, "rules": {"nodes": [
                    {"parameters": {"requiredStatusChecks": [{"context": "test"}, {"context": "title"}]}}
                  ]}}},
                  "commits": {"nodes": [{"commit": {"statusCheckRollup": {"contexts": {
                    "pageInfo": {"hasNextPage": \(hasMoreChecks), "endCursor": "c1"},
                    "nodes": [{"__typename": "StatusContext", "context": "test", "state": "SUCCESS", "isRequired": true}]
                  }}}}]}
                }}}
                """)
        }
    }

    // GitHub returns UNKNOWN until it has computed the merge state. DIRTY means conflicts, which
    // hide a missing check.
    @Test(arguments: ["BLOCKED", "UNKNOWN", "DIRTY", "A_STATE_GITHUB_ADDS_LATER"])
    func loadingAPullRequestWithPassedChecksFindsAMissingRequiredCheck(mergeState: String) async throws {
        let client = client(respond: try passedPullRequest(mergeState: mergeState))
        #expect(try await client.pullRequests(ids: ["PR_1"]).map(\.checkState) == [.missing])
        #expect(StubProtocol.requests.withLock { $0.last?.body.contains(#""b0":"refs\/heads\/"#) } == true)

        // Loading the pull request by number, as Hermes does after a webhook, sets the same state.
        guard case .pullRequest(let one) = try await client.item(ItemKey(repository: repository, number: 1)) else {
            Issue.record("Expected a pull request")
            return
        }
        #expect(one.checkState == .missing)
    }

    @Test func aRequiredCheckThatMayBeOnALaterPageDoesNotCountAsMissing() async throws {
        let client = client(respond: try passedPullRequest(mergeState: "BLOCKED", hasMoreChecks: true))
        #expect(try await client.pullRequests(ids: ["PR_1"]).map(\.checkState) == [.passed])
    }

    @Test(arguments: ["CLEAN", "UNSTABLE"])
    func aPullRequestThatMeetsItsRequirementsLoadsWithOneRequest(mergeState: String) async throws {
        let client = client(respond: try passedPullRequest(mergeState: mergeState))
        #expect(try await client.pullRequests(ids: ["PR_1"]).map(\.checkState) == [.passed])
        #expect(StubProtocol.requests.withLock { $0.count } == 1)
    }

    @Test(arguments: [
        // Classic protection and a ruleset both require "lint". The rules of other types require no checks.
        (#"""
        {"refUpdateRule": {"requiredStatusCheckContexts": ["build", "lint"]}, "rules": {"nodes": [
          {"parameters": {"requiredStatusChecks": [{"context": "lint"}, {"context": "title"}]}},
          {"parameters": {}}, {"parameters": null},
          {"parameters": {"requiredStatusChecks": [{"context": "scan"}]}}
        ]}}
        """#, ["build", "lint", "title", "scan"]),
        (#"{"refUpdateRule": null, "rules": {"nodes": []}}"#, []),
        // The branch is gone.
        ("null", []),
    ])
    func readinessListsTheRequiredChecksOfTheRulesBranch(ref: String, required: [String]) async throws {
        let client = client { _ in
            .init(body: """
                {"data": {"repository": {
                  "autoMergeAllowed": true, "mergeCommitAllowed": false, "squashMergeAllowed": true, "rebaseMergeAllowed": false,
                  "viewerDefaultMergeMethod": "SQUASH", "viewerPermission": "WRITE", "ref": \(ref),
                  "pullRequest": {"mergeStateStatus": "BLOCKED", "isDraft": false, "viewerCanMergeAsAdmin": false,
                                  "viewerCanEnableAutoMerge": true, "viewerCanDisableAutoMerge": false}
                }}}
                """)
        }

        let readiness = try await client.mergeReadiness(repository: repository, number: 1, rulesBranch: "main")

        #expect(readiness.requiredChecks == required)
        #expect(StubProtocol.requests.withLock { $0.last?.body.contains(#""branch":"refs\/heads\/main""#) } == true)
    }

    @Test func pullRequestListRetriesAGatewayTimeout() async throws {
        let respond = try pullRequestList()
        let failed = OSAllocatedUnfairLock<Set<String>>(initialState: [])
        // Every request fails once: 2 search pages and 3 loads by ID.
        let client = client { request in
            failed.withLock { $0.insert(request.body).inserted } ? .init(status: 502, body: "<html>") : respond(request)
        }

        let pullRequests = try await client.pullRequests(ids: client.pullRequestIDs(matching: PullRequestSearch.open(owner: "o")))

        #expect(pullRequests.count == 25)
        #expect(StubProtocol.requests.withLock { $0.count } == 10)
    }

    @Test func pullRequestListWaitsOutASecondaryRateLimit() async throws {
        let respond = try pullRequestList()
        let limited = OSAllocatedUnfairLock(initialState: false)
        // The first request is asked to back off for a second.
        let client = client { request in
            limited.withLock { done in defer { done = true }; return !done }
                ? .init(status: 403, body: #"{"message": "secondary rate limit"}"#, headers: ["retry-after": "1"])
                : respond(request)
        }

        let pullRequests = try await client.pullRequests(ids: client.pullRequestIDs(matching: PullRequestSearch.open(owner: "o")))

        #expect(pullRequests.count == 25)
    }

    @Test func repositoriesKeepOnlyThoseTheViewerCanPushTo() async throws {
        let client = client { request in
            guard request.body.contains("nodes(ids:") else {
                return .init(body: """
                    {"data": {"repositoryOwner": {"repositories": {"pageInfo": {"hasNextPage": false, "endCursor": null},
                      "nodes": [{"id": "R_write", "viewerPermission": "WRITE"}, {"id": "R_read", "viewerPermission": "READ"},
                                {"id": "R_admin", "viewerPermission": "ADMIN"}, {"id": "R_triage", "viewerPermission": "TRIAGE"}]}}}}
                    """)
            }
            let nodes = request.body.matches(of: /"(R_[a-z]+)"/).map { match in
                #"{"name": "\#(match.1)", "owner": {"login": "o"}, "url": "https://github.com/o/\#(match.1)", "isPrivate": false, "issues": {"totalCount": 3}}"#
            }
            return .init(body: #"{"data": {"nodes": [\#(nodes.joined(separator: ","))]}}"#)
        }

        let repositories = try await client.repositories(owner: "o")

        #expect(repositories.map(\.ref.name) == ["R_write", "R_admin"])
        #expect(repositories.allSatisfy { $0.openIssueCount == 3 })
        // One page of the list, then one request for the counts of the two kept.
        #expect(StubProtocol.requests.withLock { $0.count } == 2)
    }

    @Test func pullRequestDetailLoadsEveryPageOfCommentsReviewsAndThreads() async throws {
        @Sendable func comment(_ id: String) -> String {
            #"{"id": "\#(id)", "databaseId": 1, "author": null, "body": "", "createdAt": "2026-01-01T00:00:00Z", "reactionGroups": []}"#
        }
        @Sendable func thread(_ id: String) -> String {
            """
            {"id": "\(id)", "path": "a.swift", "line": 1, "startLine": null, "diffSide": "RIGHT", "startDiffSide": null,
             "isResolved": false, "isOutdated": false, "comments": {"nodes": []}}
            """
        }
        @Sendable func connection(_ nodes: [String], endCursor: String? = nil) -> String {
            let next = endCursor.map { #""\#($0)""# } ?? "null"
            return """
                {"pageInfo": {"hasNextPage": \(endCursor != nil), "endCursor": \(next)}, "nodes": [\(nodes.joined(separator: ","))]}
                """
        }
        @Sendable func page(_ connection: String) -> StubProtocol.Response {
            .init(body: #"{"data": {"repository": {"pullRequest": {"page": \#(connection)}}}}"#)
        }
        let firstPage = """
            {"data": {"repository": {"pullRequest": {
              "id": "PR_1", "body": "", "reactionGroups": [],
              "comments": \(connection([comment("c1")], endCursor: "comments-1")),
              "reviews": \(connection([])),
              "reviewRequests": {"nodes": []}, "commits": {"nodes": []},
              "reviewThreads": \(connection([thread("t1")], endCursor: "threads-1"))
            }}}}
            """
        let client = client { request in
            if request.body.contains(#""after":"comments-1""#) { return page(connection([comment("c2")], endCursor: "comments-2")) }
            if request.body.contains(#""after":"comments-2""#) { return page(connection([comment("c3")])) }
            if request.body.contains(#""after":"threads-1""#) { return page(connection([thread("t2")])) }
            return .init(body: firstPage)
        }

        let detail = try await client.pullRequestDetail(repository: repository, number: 1)

        #expect(detail.comments.map(\.id) == ["c1", "c2", "c3"])
        #expect(detail.reviewThreads.map(\.id) == ["t1", "t2"])
        let bodies = StubProtocol.requests.withLock { $0.map(\.body) }
        #expect(bodies.count == 4)
        #expect(bodies.filter { $0.contains("page: comments(") }.count == 2)
        #expect(bodies.filter { $0.contains("page: reviewThreads(") }.count == 1)
    }

    private let submission = ReviewSubmission(
        pullRequestID: "PR_1", commitOID: "abc", event: .comment, body: "Summary",
        threads: [
            .init(path: "a.swift", end: .init(line: 1, side: .right), body: "One"),
            .init(path: "b.swift", end: .init(line: 2, side: .right), body: "Two"),
        ],
        replies: [.init(threadID: "PRRT_1", body: "Done.")]
    )

    /// Answers the requests of `submitReview`. `pending` is the ID of the
    /// viewer's pending review. `rejected` is the body of a thread GitHub
    /// answers with a null thread.
    private func reviewResponder(
        pending: String?, rejected: String? = nil
    ) -> @Sendable (StubProtocol.Recorded) -> StubProtocol.Response {
        { request in
            func result(_ json: String) -> StubProtocol.Response { .init(body: #"{"data": {"result": \#(json)}}"#) }
            switch Self.mutation(request) {
            case "addPullRequestReviewThread":
                if let rejected, request.body.contains(#""body":"\#(rejected)""#) { return result(#"{"thread": null}"#) }
                let id = request.body.contains(#""body":"One""#) ? "PRRC_one" : "PRRC_two"
                return result(#"{"thread": {"comments": {"nodes": [{"id": "\#(id)"}]}}}"#)
            case "addPullRequestReviewThreadReply":
                return result(#"{"comment": {"id": "PRRC_reply"}}"#)
            case "addPullRequestReview", "submitPullRequestReview":
                return result(#"{"pullRequestReview": {"id": "PRR_done", "url": "https://github.com/o/r/pull/1"}}"#)
            case nil:
                let nodes = pending.map { #"{"id": "\#($0)"}"# } ?? ""
                return .init(body: #"{"data": {"node": {"reviews": {"nodes": [\#(nodes)]}}}}"#)
            default:
                return result(#"{"clientMutationId": null}"#)
            }
        }
    }

    /// The mutation a request runs. Nil for a query.
    private static func mutation(_ request: StubProtocol.Recorded) -> String? {
        request.body.firstMatch(of: /result: (\w+)\(/).map { String($0.1) }
    }

    private var mutations: [String?] { StubProtocol.requests.withLock { $0.map(Self.mutation) } }

    @Test func aReviewWithoutAPendingOneIsCreated() async throws {
        let client = client(respond: reviewResponder(pending: nil))

        let review = try await client.submitReview(submission)

        #expect(review.id == "PRR_done")
        #expect(mutations == [nil, "addPullRequestReview", "addPullRequestReviewThreadReply", "submitPullRequestReview"])
    }

    @Test func aPendingReviewGetsTheThreadsAndRepliesAndIsSubmitted() async throws {
        let client = client(respond: reviewResponder(pending: "PRR_web"))

        let review = try await client.submitReview(submission)

        #expect(review.id == "PRR_done")
        #expect(mutations == [
            nil, "addPullRequestReviewThread", "addPullRequestReviewThread", "addPullRequestReviewThreadReply",
            "submitPullRequestReview",
        ])
        let bodies = StubProtocol.requests.withLock { $0.map(\.body) }
        #expect(bodies.dropFirst().allSatisfy { $0.contains(#""pullRequestReviewId":"PRR_web""#) })
    }

    @Test func aFailedAdditionToAPendingReviewDeletesItsCommentsAndKeepsTheReview() async throws {
        let client = client(respond: reviewResponder(pending: "PRR_web", rejected: "Two"))

        await #expect(throws: GitHubError.graphQL([.init(message: "b.swift, line 2 is not part of the diff.", type: nil)])) {
            try await client.submitReview(submission)
        }
        #expect(mutations == [
            nil, "addPullRequestReviewThread", "addPullRequestReviewThread", "deletePullRequestReviewComment",
        ])
        #expect(StubProtocol.requests.withLock { $0.last?.body.contains(#""id":"PRRC_one""#) } == true)
    }

    @Test func aGatewayTimeoutThatPersistsIsThrown() async throws {
        let client = client { _ in .init(status: 502) }

        await #expect(throws: GitHubError.http(status: 502, message: "")) {
            try await client.pullRequests(ids: client.pullRequestIDs(matching: PullRequestSearch.open(owner: "o")))
        }
        #expect(StubProtocol.requests.withLock { $0.count } == 3)
    }

    @Test func concurrentCallsReadTheTokenOnce() async throws {
        let tokens = TokenCounter()
        let client = client(tokens: tokens) { _ in .init(body: "{}") }

        async let first = client.get("/a")
        async let second = client.get("/b")
        async let third = client.get("/c")
        _ = try await (first, second, third)

        #expect(await tokens.reads == 1)
        #expect(StubProtocol.requests.withLock { $0.map(\.authorization) } == Array(repeating: "Bearer token-1", count: 3))
    }

    @Test func aRejectedTokenIsReadAgain() async throws {
        let client = client { request in
            request.authorization == "Bearer token-1" ? .init(status: 401, body: #"{"message": "Bad credentials"}"#) : .init()
        }

        await #expect(throws: GitHubError.http(status: 401, message: "Bad credentials")) {
            try await client.get("/user")
        }
        _ = try await client.get("/user")

        #expect(StubProtocol.requests.withLock { $0.map(\.authorization) } == ["Bearer token-1", "Bearer token-2"])
    }

    @Test func aFailedTokenReadIsNotKept() async throws {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        StubProtocol.respond.withLock { $0 = { _ in .init() } }
        let client = GitHubClient(session: StubProtocol.session()) {
            if attempts.withLock({ $0 += 1; return $0 }) == 1 { throw GitHubError.ghNotLoggedIn(message: "") }
            return "token"
        }

        await #expect(throws: GitHubError.ghNotLoggedIn(message: "")) { try await client.get("/user") }
        _ = try await client.get("/user")
    }

    @Test func aCancelledRequestThrowsCancellationError() async throws {
        let client = client { _ in .init() }

        // The token read takes 50 ms, so the request starts after the cancellation.
        let task = Task { try await client.get("/user") }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func restReadsSkipTheCache() async throws {
        let client = client { _ in .init() }

        let path = "/repos/o/r/actions/jobs/7"
        _ = try await client.get(path)
        // The cancelled request of the test before this one can still reach the stub, after this
        // test has cleared the list. It is for another path.
        let policies = StubProtocol.requests.withLock { $0.filter { $0.path == path }.map(\.cachePolicy) }
        #expect(policies == [.reloadIgnoringLocalCacheData])
    }

    @Test func aRefusedDiffIsTooLarge() async throws {
        let client = client { _ in .init(status: 406, body: #"{"message": "Sorry, the diff exceeded the maximum number of files (300)"}"#) }

        await #expect(throws: GitHubError.diffTooLarge) {
            try await client.pullRequestDiff(repository: repository, number: 1)
        }
        #expect(StubProtocol.requests.withLock { $0.map(\.path) } == ["/repos/o/r/pulls/1"])
    }

    @Test func pullRequestFilesRequestsPagesUntilOneIsShort() async throws {
        let client = client { request in
            let count = request.query == "per_page=30&page=3" ? 1 : 30
            let file = #"{"filename": "a", "status": "added", "sha": null, "additions": 1, "deletions": 0}"#
            return .init(body: "[\(Array(repeating: file, count: count).joined(separator: ","))]")
        }

        #expect(try await client.pullRequestFiles(repository: repository, number: 1).count == 61)
        #expect(StubProtocol.requests.withLock { $0.map(\.query) } == (1...3).map { "per_page=30&page=\($0)" })
        #expect(StubProtocol.requests.withLock { $0.allSatisfy { $0.path == "/repos/o/r/pulls/1/files" } })
    }

    @Test func aPullRequestWithMoreFilesThanGitHubListsIsTooLarge() async throws {
        let client = client { _ in
            let file = #"{"filename": "a", "status": "added", "sha": null, "additions": 1, "deletions": 0}"#
            return .init(body: "[\(Array(repeating: file, count: 30).joined(separator: ","))]")
        }

        await #expect(throws: GitHubError.diffTooLarge) {
            try await client.pullRequestFiles(repository: repository, number: 1)
        }
        #expect(StubProtocol.requests.withLock { $0.count } == 100)
    }

    @Test(arguments: [404, 410]) func aMissingJobLogIsUnavailable(status: Int) async throws {
        let client = client { _ in .init(status: status) }

        await #expect(throws: GitHubError.logsUnavailable) {
            try await client.jobLogs(repository: repository, jobID: 7)
        }
    }

    @Test func aStackListsItsPullRequestsFromTheBottomUp() async throws {
        let client = client { _ in .init(body: #"{"number": 97, "pull_requests": [{"number": 94}, {"number": 95}, {"number": 96}]}"#) }

        #expect(try await client.stackPullRequests(repository: repository, number: 97) == [94, 95, 96])
        #expect(StubProtocol.requests.withLock { $0.map(\.path) } == ["/repos/\(repository.owner)/\(repository.name)/stacks/97"])
    }

    @Test func mergingAStackPollsUntilGitHubReportsTheResult() async throws {
        let client = client { request in
            request.method == "PUT"
                ? .init(status: 202, body: #"{"status":"pending","details":{"message":"Merge request enqueued.","uuid":"u-1"}}"#)
                : .init(body: #"{"status":"failed","details":{"message":"Required status check \"build\" is expected."}}"#)
        }

        await #expect(throws: GitHubError.stackMergeFailed(message: #"Required status check "build" is expected."#)) {
            try await client.mergeStack(repository: repository, upTo: 8, method: .squash, expectedHeadOID: "abc")
        }
        let sent = StubProtocol.requests.withLock { $0 }
        let path = "/repos/\(repository.owner)/\(repository.name)/pulls/8/merge-async"
        #expect(sent.map { "\($0.method) \($0.path)" } == ["PUT \(path)", "GET \(path)/u-1"])
        let body = try JSONDecoder().decode([String: String].self, from: Data(try #require(sent.first).body.utf8))
        #expect(body == ["merge_method": "squash", "sha": "abc"])
    }

    @Test func mergingAStackReturnsWithoutPollingWhenGitHubMergesAtOnce() async throws {
        let client = client { _ in .init(body: #"{"status":"merged","details":{"message":"Pull request was merged.","sha":"abc"}}"#) }

        try await client.mergeStack(repository: repository, upTo: 8, method: .merge, expectedHeadOID: "abc")
        #expect(StubProtocol.requests.withLock { $0.count } == 1)
    }

    @Test func rerunsPostToTheJobAndTheRun() async throws {
        let client = client { _ in .init(status: 201) }

        try await client.rerunJob(repository: repository, jobID: 7)
        try await client.rerunFailedJobs(repository: repository, runID: 9)
        let sent = StubProtocol.requests.withLock { $0.map { "\($0.method) \($0.path)" } }
        #expect(sent == [
            "POST /repos/\(repository.owner)/\(repository.name)/actions/jobs/7/rerun",
            "POST /repos/\(repository.owner)/\(repository.name)/actions/runs/9/rerun-failed-jobs",
        ])
    }

    @Test func aRefusedRerunSaysWhy() async throws {
        let client = client { _ in .init(status: 403, body: #"{"message":"Resource not accessible by integration"}"#) }

        await #expect(throws: GitHubError.http(status: 403, message: "Resource not accessible by integration")) {
            try await client.rerunJob(repository: repository, jobID: 7)
        }
    }

    @Test func jobLogsDropTheByteOrderMark() async throws {
        let client = client { _ in .init(body: "\u{FEFF}2026-01-01T00:00:00Z line") }

        #expect(try await client.jobLogs(repository: repository, jobID: 7) == "2026-01-01T00:00:00Z line")
    }

    // MARK: Relay discovery

    private var relayTenant: RelayTenant {
        RelayTenant(server: URL(string: "https://relay.example.com")!, id: String(repeating: "0a", count: 16))!
    }

    @Test func anAccountsPublishedRelayIsReadFromItsDotGitHubRepository() async throws {
        let file = String(decoding: RelayDiscovery.file(for: relayTenant), as: UTF8.self)
        let client = client { _ in .init(body: file) }

        #expect(try await client.publishedRelay(of: "acme") == relayTenant)
        #expect(StubProtocol.requests.withLock { $0.map(\.path) } == ["/repos/acme/.github-private/contents/hermes-relay.json"])
    }

    @Test func anAccountWithNoFilePublishesNoRelay() async throws {
        let missing = client { _ in .init(status: 404, body: #"{"message": "Not Found"}"#) }
        #expect(try await missing.publishedRelay(of: "acme") == nil)

        // A file that names a tenant Hermes refuses is no relay either: anyone who can write there wrote it.
        let unsafe = client { _ in .init(body: #"{"server": "http://relay.example.com", "tenant": "\#(String(repeating: "0a", count: 16))"}"#) }
        #expect(try await unsafe.publishedRelay(of: "acme") == nil)
    }

    @Test func publishingCommitsTheFileAndReplacesAnOlderOne() async throws {
        let client = client { request in
            switch (request.method, request.path) {
            case ("GET", "/repos/acme/.github-private"): .init(body: "{}")
            case ("GET", _): .init(body: #"{"sha": "old-sha"}"#)
            default: .init(status: 200, body: "{}")
            }
        }

        #expect(try await client.publishRelay(relayTenant, for: "acme") == .published)

        let sent = StubProtocol.requests.withLock { $0 }
        #expect(sent.map { "\($0.method) \($0.path)" } == [
            "GET /repos/acme/.github-private", "GET /repos/acme/.github-private/contents/hermes-relay.json",
            "PUT /repos/acme/.github-private/contents/hermes-relay.json",
        ])
        let body = try #require(try JSONSerialization.jsonObject(with: Data(sent[2].body.utf8)) as? [String: String])
        #expect(body["sha"] == "old-sha")
        let content = try #require(body["content"].flatMap { Data(base64Encoded: $0) })
        #expect(RelayDiscovery.tenant(in: content) == relayTenant)
    }

    @Test func publishingWithoutADotGitHubRepositoryCommitsNothing() async throws {
        let client = client { _ in .init(status: 404, body: #"{"message": "Not Found"}"#) }

        #expect(try await client.publishRelay(relayTenant, for: "acme") == .noRepository)
        #expect(StubProtocol.requests.withLock { $0.map(\.method) } == ["GET"])
    }
}

@Suite struct SubprocessTests {
    private let shell = URL(fileURLWithPath: "/bin/sh")

    @Test func outputLargerThanAPipeBufferOnBothStreamsDoesNotStall() async throws {
        let script = "head -c 300000 /dev/zero | tr '\\0' e >&2; head -c 300000 /dev/zero | tr '\\0' o; exit 3"
        let result = try await GitHubAuth.run(shell, ["-c", script])

        #expect(result.status == 3)
        #expect(result.stdout.count == 300_000)
        #expect(result.stderr.count == 300_000)
    }

    @Test func aProgramThatHangsIsKilledAtTheTimeout() async throws {
        let start = ContinuousClock.now
        let result = try await GitHubAuth.run(shell, ["-c", "trap '' TERM; exec sleep 30"], timeout: 0.3)

        #expect(result.status == SIGKILL)
        #expect(ContinuousClock.now - start < .seconds(10))
    }
}
