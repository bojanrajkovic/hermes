import DiffKit
import Foundation
import Testing
import GitHubKit

/// Read-only calls against github.com with the token from `gh`. Run with
/// `HERMES_LIVE=1 swift test --filter GitHubKitTests`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HERMES_LIVE"] == "1"))
struct LiveTests {
    private let client = GitHubClient()

    @Test func readsAnAccountsPullRequestsIssuesAndChecks() async throws {
        let viewer = try await client.viewer()
        #expect(viewer.accounts.first?.login == viewer.login)

        let repositories = try await client.repositories(owner: viewer.login)
        #expect(!repositories.isEmpty)

        let pullRequests = try await client.pullRequests(ids: client.pullRequestIDs(matching: PullRequestSearch.open(owner: viewer.login)))
        guard let pullRequest = pullRequests.first else { return }

        let detail = try await client.pullRequestDetail(repository: pullRequest.repository, number: pullRequest.number)
        #expect(detail.id == pullRequest.id)

        let revision = try await client.pullRequestRevision(repository: pullRequest.repository, number: pullRequest.number)
        #expect(revision.headOID.count == 40)

        let diff = try await client.pullRequestDiff(repository: pullRequest.repository, number: pullRequest.number)
        #expect(diff.hasPrefix("diff --git"))

        let checks = try await client.checks(repository: pullRequest.repository, commitOID: pullRequest.headOID).checks
        let job = checks.lazy.compactMap { check -> CheckRun? in
            // A skipped job never ran, so it has no log.
            if case .run(let run) = check, run.workflow != nil, run.conclusion == .success { run } else { nil }
        }.first
        if let job {
            let log = try await client.jobLogs(repository: pullRequest.repository, jobID: job.databaseID)
            #expect(log.first?.isNumber == true, "A log line starts with its timestamp")
        }

        await #expect(throws: GitHubError.logsUnavailable) {
            try await client.jobLogs(repository: pullRequest.repository, jobID: 1)
        }

        let issues = try await client.issues(repository: pullRequest.repository, pageSize: 2)
        #expect(issues.items.count <= 2)
        if let issue = issues.items.first {
            _ = try await client.issueDetail(repository: pullRequest.repository, number: issue.number)
        }
        if issues.hasNextPage {
            let next = try await client.issues(repository: pullRequest.repository, pageSize: 2, after: issues.endCursor)
            #expect(Set(next.items.map(\.id)).isDisjoint(with: issues.items.map(\.id)))
        }
    }

    @Test func aDiffOverGitHubsFileLimitIsTooLarge() async throws {
        // 836 changed files; GitHub renders at most 300.
        await #expect(throws: GitHubError.diffTooLarge) {
            try await client.pullRequestDiff(repository: RepositoryRef(owner: "rust-lang", name: "rust"), number: 149_543)
        }
    }

    @Test func aDiffOverTheLineLimitIsBuiltFromTheFileList() async throws {
        let repository = RepositoryRef(owner: "denoland", name: "deno")
        await #expect(throws: GitHubError.diffTooLarge) {
            try await client.pullRequestDiff(repository: repository, number: 17_648)
        }

        let files = try await client.pullRequestFiles(repository: repository, number: 17_648)
        let diff = Diff(parsing: PullRequestFile.unifiedDiff(of: files))
        #expect(diff.files.count == 123)
        // The counts that the pull request's page shows.
        #expect(diff.files.reduce(0) { $0 + $1.additions } == 39_975)
        #expect(diff.files.reduce(0) { $0 + $1.deletions } == 40_114)
        #expect(diff.files.count { $0.content == .omitted } == 5)
    }

    /// The pull request has 182 added, removed, modified, and renamed files. Some of the renamed
    /// files have no changes.
    @Test func aDiffBuiltFromTheFileListMatchesGitHubsDiff() async throws {
        let repository = RepositoryRef(owner: "cognitedata", name: "cognite-sdk-js")
        let expected = Diff(parsing: try await client.pullRequestDiff(repository: repository, number: 381))
        let files = try await client.pullRequestFiles(repository: repository, number: 381)
        let built = Diff(parsing: PullRequestFile.unifiedDiff(of: files))

        #expect(built.files.map(\.change) == expected.files.map(\.change))
        #expect(built.files.map(\.additions) == expected.files.map(\.additions))
        #expect(built.files.map(\.deletions) == expected.files.map(\.deletions))
        for (built, expected) in zip(built.files, expected.files) where built.content != .omitted {
            // The file list joins two hunks that are one line apart, so the test compares only the changed lines.
            func changes(_ file: FileDiff) -> [DiffLine] { file.hunks.flatMap(\.lines).filter { $0.kind != .context } }
            #expect(changes(built) == changes(expected), "\(built.path)")
        }
    }

    @Test func anOrganizationsPullRequestsAreAllInItsRepositories() async throws {
        let pullRequests = try await client.pullRequests(ids: client.pullRequestIDs(matching: PullRequestSearch.open(owner: "vapor")))
        #expect(pullRequests.count > 50, "More than one page")
        #expect(pullRequests.allSatisfy { $0.repository.owner == "vapor" })
        #expect(Set(pullRequests.map(\.id)).count == pullRequests.count)
    }

    @Test func aMissingRepositoryIsAGraphQLNotFoundError() async throws {
        let missing = RepositoryRef(owner: "github", name: "this-repository-does-not-exist-hermes")
        await #expect {
            try await client.pullRequestRevision(repository: missing, number: 1)
        } throws: { error in
            guard case GitHubError.graphQL(let errors) = error else { return false }
            return errors.contains { $0.type == "NOT_FOUND" }
        }
    }
}
