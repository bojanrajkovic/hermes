#if os(iOS)
import AccountsUI
import Foundation
import GitHubKit
import os
import StateKit

/// A debug build's launch switches. Launched with `HERMES_DEMO=1`, the app shows invented
/// users and pull requests, so a script can take screenshots without a sign-in.
enum Demo {
    #if DEBUG
    static let isOn = ProcessInfo.processInfo.environment["HERMES_DEMO"] == "1"
    /// The screen that the app starts on, from `HERMES_SCREEN`.
    static let screen = ProcessInfo.processInfo.environment["HERMES_SCREEN"]
    /// True when `screen` shows the definition sheet over a diff.
    static let showsDefinition = ["definition", "references", "definition-partial"].contains(screen)
    /// True when `screen` shows a pull request's changed files.
    static let showsFiles = ["files", "diff", "threads"].contains(screen) || showsDefinition
    /// The path of the file whose diff the `diff`, `threads`, and definition screens show, from `HERMES_FILE`.
    /// The default is the file that the demo's review threads are on.
    static let file = ProcessInfo.processInfo.environment["HERMES_FILE"] ?? "Sources/Hermes/Relays.swift"
    /// The identifier that the definition screens look up. The default file's diff uses it,
    /// and `Demo.repositoryFiles` defines it.
    static let identifier = "RepositoryRef"
    #else
    static let isOn = false
    static let screen: String? = nil
    #endif
}

#if DEBUG
extension Demo {
    /// Fills `viewer`'s lists with invented pull requests in two repositories. Every Inbox
    /// filter lists at least one of the pull requests, and three of them form a stack. Each
    /// pull request's page has a description, comments, a review, two review threads,
    /// commits, and checks. The threads and the viewed files use paths from `Demo.diff`.
    @MainActor
    static func fill(_ store: GitHubStore, viewer: String) {
        let now = Date.now
        let relay = { StackEntry(stackID: "S_relay", stackNumber: 4, size: 3, baseRefName: "main", position: $0) }

        func user(_ login: String, bot: Bool = false) -> User {
            User(login: login, avatarURL: URL(string: "https://github.com/\(login).png")!, isBot: bot)
        }
        func pullRequest(
            _ number: Int, _ title: String, in name: String = "hermes", by author: String, hoursAgo: Double,
            lines: (added: Int, deleted: Int), checks: ChecksRollup = .passed, draft: Bool = false,
            review: ReviewDecision? = nil, stack: StackEntry? = nil, requested: [Reviewer] = [], reviewed: String? = nil
        ) -> PullRequest {
            let repository = RepositoryRef(owner: viewer, name: name)
            let updated = now.addingTimeInterval(-hoursAgo * 3600)
            return PullRequest(
                id: "PR_\(name)_\(number)", number: number, title: title,
                url: URL(string: "https://github.com/\(repository)/pull/\(number)")!, repository: repository,
                author: user(author, bot: author == "renovate"), isDraft: draft,
                createdAt: updated.addingTimeInterval(-2 * 86400), updatedAt: updated, headRefName: "branch-\(number)",
                baseRefName: "main", headOID: "head-\(number)", reviewDecision: review, additions: lines.added,
                deletions: lines.deleted, changedFileCount: 8, mergeable: .mergeable, labels: [], checkState: checks,
                stack: stack, closingIssueNumbers: [], requestedReviewers: requested, viewerReviewedCommit: reviewed
            )
        }

        let mentioned = pullRequest(
            58, "Add HCL to go to definition", in: "hermes-playground", by: "hubot", hoursAgo: 26, lines: (32, 4)
        )
        let pullRequests = [
            pullRequest(
                236, "Reload review threads when a delivery names them", by: "octocat", hoursAgo: 0.2, lines: (226, 56),
                review: .reviewRequired, requested: [.user(login: viewer)]
            ),
            pullRequest(
                229, "Keep the stack switcher's place after a rebase", by: viewer, hoursAgo: 1, lines: (61, 17),
                review: .changesRequested
            ),
            pullRequest(233, "Show optional check failures as warnings", by: viewer, hoursAgo: 3, lines: (90, 12), checks: .failed),
            pullRequest(239, "Update dependency pnpm to v12.31.0", by: "renovate", hoursAgo: 4, lines: (2, 2)),
            pullRequest(
                225, "Relay: close sockets when access changes", by: "octocat", hoursAgo: 5, lines: (148, 40),
                checks: .pending, stack: relay(2), reviewed: "an-earlier-head"
            ),
            pullRequest(224, "Relay: sign each delivery", by: "octocat", hoursAgo: 6, lines: (96, 8), stack: relay(1)),
            pullRequest(226, "Relay: reconnect after a server restart", by: "octocat", hoursAgo: 7, lines: (57, 21), stack: relay(3)),
            pullRequest(
                238, "Update dependency tree-sitter-c-sharp to 0.25.1", by: "renovate", hoursAgo: 9, lines: (4, 4),
                checks: .failed
            ),
            mentioned,
            pullRequest(
                218, "Cache issue lists between launches", by: viewer, hoursAgo: 49, lines: (77, 9), review: .approved
            ),
            pullRequest(240, "Lay out the pull request page for iPad", by: viewer, hoursAgo: 70, lines: (12, 3), draft: true),
        ]
        let repositories = ["hermes", "hermes-playground"].map { name in
            let repository = RepositoryRef(owner: viewer, name: name)
            return Repository(ref: repository, url: URL(string: "https://github.com/\(repository)")!, isPrivate: false, openIssueCount: 0)
        }
        store.fill(account: viewer, pullRequests: pullRequests, repositories: repositories, mentions: [mentioned.id])
        for pullRequest in pullRequests {
            store.fill(
                pullRequest, detail: detail(of: pullRequest, viewer: user(viewer), reviewer: user("hubot")),
                checks: checks(of: pullRequest), viewedPaths: ["PROGRESS.md", "Sources/StateKit/GitHubStore+Loading.swift"]
            )
        }
    }

    /// Returns an invented conversation for `pullRequest`'s page: a description, two comments,
    /// a review that requests changes, one open review thread, and one resolved thread.
    private static func detail(of pullRequest: PullRequest, viewer: User, reviewer: User) -> PullRequestDetail {
        let opened = pullRequest.createdAt
        func comment(_ id: String, by author: User?, hours: Double, _ body: String) -> Comment {
            Comment(
                id: "\(pullRequest.id)_\(id)", databaseID: abs(id.hashValue), author: author, body: body,
                createdAt: opened.addingTimeInterval(hours * 3600)
            )
        }
        func thread(_ id: String, line: Int, resolved: Bool, _ comments: [Comment]) -> ReviewThread {
            ReviewThread(
                id: "\(pullRequest.id)_\(id)", path: "Sources/Hermes/Relays.swift", line: line, startLine: nil,
                diffSide: .right, startDiffSide: nil, isResolved: resolved, isOutdated: false, comments: comments
            )
        }

        return PullRequestDetail(
            id: pullRequest.id,
            body: """
                A relay delivery about a review thread now reloads that thread at once. Before, the thread waited for the next refresh.

                - Reads the thread's ID from the delivery
                - Reloads only that thread, and only while a screen shows it

                ```swift
                if store.isShowing(.pullRequest(key)) { await store.reload(thread) }
                ```
                """,
            comments: [
                comment("c1", by: reviewer, hours: 3, "Does this also cover a thread that someone resolved on github.com?"),
                comment("c2", by: pullRequest.author, hours: 21, "Yes. The delivery names the thread either way, and the [webhook docs](https://docs.github.com/webhooks) list both events. [#226](https://github.com/\(pullRequest.repository.owner)/hermes/pull/226) covers a reconnect."),
            ],
            reviews: [
                Review(
                    id: "\(pullRequest.id)_r1", author: reviewer, state: .changesRequested,
                    body: "One question about when the reload runs.", submittedAt: opened.addingTimeInterval(6 * 3600)
                ),
            ],
            requestedReviewers: pullRequest.requestedReviewers.isEmpty ? [] : [.user(viewer)],
            commits: [
                Commit(oid: "4f2a91c7d0e3", headline: "Read the thread's ID from a delivery"),
                Commit(oid: "b81d3e05aa42", headline: "Reload the thread that a delivery names"),
                Commit(oid: "07c6f9d21be8", headline: "Reload only while a screen shows the pull request"),
            ],
            reviewThreads: [
                thread("t1", line: 485, resolved: false, [
                    comment("t1a", by: reviewer, hours: 5, "Should this also run on the tenant's first session?"),
                    comment("t1b", by: pullRequest.author, hours: 20, "No. The first session has no earlier list to compare with, and a test covers it."),
                ]),
                thread("t2", line: 106, resolved: true, [
                    comment("t2a", by: reviewer, hours: 5.5, "This comment is out of date."),
                ]),
            ]
        )
    }

    /// Returns eight invented checks in three workflows. Their states match the rollup that
    /// `pullRequest`'s row shows.
    private static func checks(of pullRequest: PullRequest) -> [Check] {
        let started = pullRequest.updatedAt.addingTimeInterval(-600)
        let names = [
            ("CI", "Compile and test", 412), ("CI", "Lint", 38), ("CI", "Relay checks", 95), ("CI", "iOS build", 301),
            ("Docs", "Links", 12), ("Docs", "Spelling", 9), ("CodeQL", "Analyze (swift)", 520), ("CodeQL", "Analyze (javascript)", 141),
        ]
        return names.enumerated().map { index, entry in
            let (workflow, name, seconds) = entry
            var status = CheckRun.Status.completed
            var conclusion: CheckRun.Conclusion? = .success
            switch (pullRequest.checkState, index) {
            case (.failed, 0): conclusion = .failure
            case (.pending, 0): (status, conclusion) = (.inProgress, nil)
            case (.pending, 3): (status, conclusion) = (.queued, nil)
            default: break
            }
            return .run(CheckRun(
                databaseID: index + 1, name: name, status: status, conclusion: conclusion,
                startedAt: status == .queued ? nil : started,
                completedAt: status == .completed ? started.addingTimeInterval(Double(seconds)) : nil,
                detailsURL: URL(string: "https://github.com/\(pullRequest.repository)/actions/runs/\(index + 1)"),
                appName: "GitHub Actions", workflow: .init(name: workflow, runID: workflow.count)
            ))
        }
    }
}

extension Demo {
    /// Creates the app's `AccountsModel`. The launch switches configure it:
    /// - `HERMES_DEMO=1` signs in two invented users.
    /// - `HERMES_TOKEN` signs in the user that the token belongs to, and stores the sign-in in
    ///   memory instead of the Keychain.
    /// - `HERMES_SCREEN=sign-in` starts a sign-in at launch.
    @MainActor
    static func accounts() -> AccountsModel {
        let environment = ProcessInfo.processInfo.environment
        let accounts: AccountsModel
        if isOn {
            accounts = AccountsModel(storage: MemoryStorage(demoUsers), defaults: UserDefaults(suiteName: "hermes-demo")!)
        } else if let token = environment["HERMES_TOKEN"], !token.isEmpty {
            let storage = MemoryStorage([])
            // This launch saves its current user in the demo's defaults, so the standard defaults
            // still contain the user that a normal launch saved.
            accounts = AccountsModel(storage: storage, defaults: UserDefaults(suiteName: "hermes-demo")!)
            Task {
                // A token from `gh` has no refresh token and doesn't expire.
                let pair = UserToken(
                    accessToken: token, accessTokenExpiresAt: .distantFuture, refreshToken: "", refreshTokenExpiresAt: .distantFuture
                )
                do {
                    let signIn = try await DeviceSignIn.signIn(with: pair)
                    storage.save(signIn)
                    accounts.show(signIn.login)
                } catch {
                    Logger(subsystem: "com.coderinserepeat.hermes", category: "sign-in")
                        .error("couldn't sign in with HERMES_TOKEN: \(error, privacy: .public)")
                }
            }
        } else {
            accounts = AccountsModel()
        }
        if environment["HERMES_SCREEN"] == "sign-in" { accounts.startSignIn() }
        return accounts
    }

    /// The invented users that `HERMES_DEMO=1` signs in. Their tokens are not real, so GitHub rejects
    /// every request made with them.
    private static var demoUsers: [SignIn] {
        ["monalisa", "octocat"].map { login in
            SignIn(
                login: login, name: nil, avatarURL: URL(string: "https://github.com/\(login).png")!,
                token: UserToken(
                    accessToken: "demo", accessTokenExpiresAt: .distantFuture, refreshToken: "demo", refreshTokenExpiresAt: .distantFuture
                )
            )
        }
    }
}

/// Keeps sign-ins in memory, for the launch switches that sign in without the Keychain.
private final class MemoryStorage: SignInStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var signIns: [SignIn]

    init(_ signIns: [SignIn]) { self.signIns = signIns }

    func all() -> [SignIn] { lock.withLock { signIns } }
    func save(_ signIn: SignIn) { lock.withLock { signIns = signIns.filter { $0.login != signIn.login } + [signIn] } }
    func remove(login: String) { lock.withLock { signIns.removeAll { $0.login == login } } }
}
#endif
#endif
