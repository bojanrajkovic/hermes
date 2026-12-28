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
    #else
    static let isOn = false
    #endif
}

#if DEBUG
extension Demo {
    /// Fills `viewer`'s lists with invented pull requests in two repositories. Every Inbox
    /// filter lists at least one of the pull requests, and three of them form a stack.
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
                deletions: lines.deleted, changedFileCount: 3, mergeable: .mergeable, labels: [], checkState: checks,
                stack: stack, closingIssueNumbers: [], requestedReviewers: requested, viewerReviewedCommit: reviewed
            )
        }

        let mentioned = pullRequest(
            58, "Add HCL to go to definition", in: "hermes-playground", by: "hubot", hoursAgo: 26, lines: (32, 4)
        )
        let pullRequests = [
            pullRequest(
                236, "Reload review threads when a delivery names them", by: "octocat", hoursAgo: 0.2, lines: (214, 38),
                requested: [.user(login: viewer)]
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
