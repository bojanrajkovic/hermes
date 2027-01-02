#if os(iOS)
import AccountsUI
import Foundation
import GitHubKit
import os
import RepoKit
import StateKit

/// A debug build's launch switches. Launched with `HERMES_DEMO=1`, the app shows invented
/// users and pull requests, so a script can take screenshots without a sign-in.
enum Demo {
    #if DEBUG
    static let isOn = ProcessInfo.processInfo.environment["HERMES_DEMO"] == "1"
    /// The screen that the app starts on, from `HERMES_SCREEN`.
    static let screen = ProcessInfo.processInfo.environment["HERMES_SCREEN"]
    /// True when `screen` shows the definition sheet over a diff.
    static let showsDefinition = ["definition", "references", "definition-partial", "definition-downloading"].contains(screen)
    /// True when `screen` shows a pull request's changed files.
    static let showsFiles = ["files", "diff", "threads", "composer", "file", "rendered", "jump", "downloading", "unpacking"].contains(screen) || showsDefinition
    /// The progress of the repository's download that `screen` shows. Nil for a screen without a download.
    static let archiveProgress: ArchiveProgress? = switch screen {
    // GitHub doesn't send the size of most archives.
    case "downloading": .downloading(bytes: 12_000_000, total: nil)
    case "definition-downloading": .downloading(bytes: 12_000_000, total: 65_000_000)
    case "unpacking": .unpacking(files: 41_000, total: 70_189)
    default: nil
    }
    /// The path of the file that the `diff`, `threads`, `composer`, `file`, `rendered`, and definition screens
    /// show, from `HERMES_FILE`. The default is the file that the demo's review threads are on. The `file` and
    /// `rendered` screens need a file whose whole text is in `Demo.repositoryFiles`, so they have their own defaults.
    static let file = ProcessInfo.processInfo.environment["HERMES_FILE"] ?? [
        "file": "Sources/StateKit/Polling.swift", "rendered": "plans/polling.md",
    ][screen ?? ""] ?? "Sources/Hermes/Relays.swift"
    /// The diff that every demo pull request shows: `diff`, then the copies of it that `HERMES_COPIES` asks
    /// for. Each copy is in a directory of its own, so a script can measure a pull request with hundreds of files.
    static let shownDiff = diff + (0..<(Int(ProcessInfo.processInfo.environment["HERMES_COPIES"] ?? "") ?? 0)).map { copy in
        [" a/", " b/", "rename from ", "rename to "].reduce(diff) { $0.replacingOccurrences(of: $1, with: "\($1)copy\(copy)/") }
    }.joined()
    /// The identifier that the definition screens look up. The default file's diff uses it,
    /// and `Demo.repositoryFiles` defines it.
    static let identifier = "RepositoryRef"
    /// The directory where the demo saves pending comments. Each launch has its own, so a
    /// launch starts with only the invented drafts.
    static let draftsRoot = FileManager.default.temporaryDirectory.appending(path: "hermes-demo-\(UUID().uuidString)")
    /// The pending comments that every demo pull request's review starts with. The paths and
    /// lines are from `Demo.diff`.
    static let drafts = [
        (path: "Sources/Hermes/Relays.swift", line: 161, body: "Does anything call this before the first session ends?"),
        (path: "relay/src/delivery.ts", line: 12, body: "Name the two cases in the comment above."),
    ]
    /// The text that the `composer` screen shows in the comment editor.
    static let reply = "A test for the first session would settle it. Could you add one?"
    #else
    static let isOn = false
    static let screen: String? = nil
    #endif
    /// True when `screen` shows the notification switches, or the message in their place.
    static let showsNotifications = ["notifications", "notifications-denied", "notifications-no-relay"].contains(screen)
    /// True when `screen` shows a pull request's checks or the page of one check.
    static let showsChecks = ["checks", "check", "check-steps", "check-summary"].contains(screen)

    /// Returns the check whose page `screen` shows over the list of checks.
    static func openedCheck(in checks: [Check]) -> Check? {
        let names = ["check": "Compile and test", "check-steps": "Compile and test", "check-summary": "Bundle size"]
        return names[screen ?? ""].flatMap { name in checks.first { $0.name == name } }
    }
}

#if DEBUG
extension Demo {
    /// Fills `viewer`'s lists with invented pull requests in two repositories. Every Inbox
    /// filter lists at least one of the pull requests. Three of them form a stack with a fourth
    /// pull request, which is merged. Each pull request's page has a description, comments, a
    /// review, two review threads, commits, and checks. The threads and the viewed files use
    /// paths from `Demo.diff`. One repository also has open issues, each with a description and
    /// comments.
    @MainActor
    static func fill(_ store: GitHubStore, viewer: String) {
        let now = Date.now
        let relay = { StackEntry(stackID: "S_relay", stackNumber: 4, size: 4, baseRefName: "main", position: $0) }

        func user(_ login: String, bot: Bool = false) -> User {
            User(login: login, avatarURL: URL(string: "https://github.com/\(login).png")!, isBot: bot)
        }
        func pullRequest(
            _ number: Int, _ title: String, in name: String = "hermes", by author: String, hoursAgo: Double,
            lines: (added: Int, deleted: Int), checks: ChecksRollup = .passed, draft: Bool = false,
            review: ReviewDecision? = nil, mergeable: MergeableState = .mergeable, stack: StackEntry? = nil,
            requested: [Reviewer] = [], reviewed: String? = nil, state: LinkedPullRequest.State = .open
        ) -> PullRequest {
            let repository = RepositoryRef(owner: viewer, name: name)
            let updated = now.addingTimeInterval(-hoursAgo * 3600)
            return PullRequest(
                id: "PR_\(name)_\(number)", number: number, title: title,
                url: URL(string: "https://github.com/\(repository)/pull/\(number)")!, repository: repository,
                author: user(author, bot: author == "renovate"), isDraft: draft,
                createdAt: updated.addingTimeInterval(-2 * 86400), updatedAt: updated, headRefName: "branch-\(number)",
                baseRefName: "main", headOID: "head-\(number)", reviewDecision: review, additions: lines.added,
                deletions: lines.deleted, changedFileCount: 11, mergeable: mergeable, labels: [], checkState: checks,
                stack: stack, closingIssues: [], requestedReviewers: requested, viewerReviewedCommit: reviewed,
                state: state
            )
        }

        let mentioned = pullRequest(
            58, "Add HCL to go to definition", in: "hermes-playground", by: "hubot", hoursAgo: 26, lines: (32, 4)
        )
        let pullRequests = [
            pullRequest(
                236, "Reload review threads when a delivery names them", by: "octocat", hoursAgo: 0.2, lines: (2545, 2024),
                review: .reviewRequired, requested: [.user(login: viewer)]
            ),
            pullRequest(
                229, "Keep the stack switcher's place after a rebase", by: viewer, hoursAgo: 1, lines: (61, 17),
                review: .changesRequested
            ),
            pullRequest(
                233, "Show optional check failures as warnings", by: viewer, hoursAgo: 3, lines: (90, 12), checks: .failed,
                review: .reviewRequired, mergeable: .conflicting
            ),
            pullRequest(239, "Update dependency pnpm to v12.31.0", by: "renovate", hoursAgo: 4, lines: (2, 2)),
            pullRequest(
                225, "Relay: close sockets when access changes", by: "octocat", hoursAgo: 5, lines: (148, 40),
                checks: .pending, stack: relay(3), reviewed: "an-earlier-head"
            ),
            pullRequest(224, "Relay: sign each delivery", by: "octocat", hoursAgo: 6, lines: (96, 8), stack: relay(2)),
            pullRequest(226, "Relay: reconnect after a server restart", by: "octocat", hoursAgo: 7, lines: (57, 21), stack: relay(4)),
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
        let hermes = RepositoryRef(owner: viewer, name: "hermes")
        let issues = demoIssues(in: hermes, now: now, author: user("hubot"), assignee: user(viewer))
        let repositories = [(hermes, issues.count), (RepositoryRef(owner: viewer, name: "hermes-playground"), 0)].map { repository, count in
            Repository(ref: repository, url: URL(string: "https://github.com/\(repository)")!, isPrivate: repository != hermes, openIssueCount: count, diskUsage: nil)
        }
        store.fill(account: viewer, pullRequests: pullRequests, repositories: repositories, mentions: [mentioned.id])
        store.fill(issues: issues, of: hermes)
        // The stack's bottom pull request has merged, so only the stack's page lists it.
        let merged = pullRequest(
            223, "Relay: record each delivery", by: "octocat", hoursAgo: 30, lines: (120, 6), stack: relay(1), state: .merged
        )
        store.fill(stack: "S_relay", members: [merged] + pullRequests.filter { $0.stack != nil }.sorted { $0.number < $1.number })
        for pullRequest in pullRequests + [merged] {
            // The viewer administers the invented repositories, so GitHub lets the viewer merge past a missing review.
            let isBlocked = [.reviewRequired, .changesRequested].contains(pullRequest.reviewDecision)
            let readiness = MergeReadiness(
                state: pullRequest.mergeable == .conflicting ? .dirty : isBlocked ? .blocked : .clean,
                allowedMethods: [.merge, .squash, .rebase], defaultMethod: .squash,
                viewerCanPush: true, isDraft: pullRequest.isDraft, viewerCanBypass: true, autoMergeAllowed: true,
                viewerCanEnableAutoMerge: true
            )
            store.fill(
                pullRequest, detail: detail(of: pullRequest, viewer: user(viewer), reviewer: user("hubot")),
                checks: checks(of: pullRequest), viewedPaths: ["PROGRESS.md", "Sources/StateKit/GitHubStore+Loading.swift"],
                readiness: readiness
            )
        }
    }

    /// Returns an invented conversation for `pullRequest`'s page: a description, two comments,
    /// a review that requests changes, and review threads. One thread is resolved, one is on several
    /// lines, and one is on a deleted line. The description, a comment, the review, and a comment in the open thread have reactions.
    private static func detail(of pullRequest: PullRequest, viewer: User, reviewer: User) -> PullRequestDetail {
        let opened = pullRequest.createdAt
        func comment(_ id: String, by author: User?, hours: Double, _ body: String, reactions: [ReactionGroup] = []) -> Comment {
            Comment(
                id: "\(pullRequest.id)_\(id)", databaseID: abs(id.hashValue), author: author, body: body,
                createdAt: opened.addingTimeInterval(hours * 3600), reactions: reactions
            )
        }
        func thread(
            _ id: String, path: String = "Sources/Hermes/Relays.swift", from start: Int? = nil, line: Int, side: GitHubKit.DiffSide = .right,
            resolved: Bool, _ comments: [Comment]
        ) -> ReviewThread {
            ReviewThread(
                id: "\(pullRequest.id)_\(id)", path: path, line: line, startLine: start,
                diffSide: side, startDiffSide: start.map { _ in side }, isResolved: resolved, isOutdated: false, comments: comments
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

                <img src="https://raw.githubusercontent.com/github/explore/main/topics/swift/swift.png" alt="The Swift logo" width="120">
                """,
            reactions: [
                ReactionGroup(kind: .thumbsUp, count: 3, viewerHasReacted: true),
                ReactionGroup(kind: .hooray, count: 1, viewerHasReacted: false),
                ReactionGroup(kind: .rocket, count: 12, viewerHasReacted: false),
            ],
            comments: [
                comment(
                    "c1", by: reviewer, hours: 3, "Does this also cover a thread that someone resolved on github.com?",
                    reactions: [ReactionGroup(kind: .eyes, count: 1, viewerHasReacted: true)]
                ),
                comment("c2", by: pullRequest.author, hours: 21, "Yes. The delivery names the thread either way, and the [webhook docs](https://docs.github.com/webhooks) list both events. [#226](https://github.com/\(pullRequest.repository.owner)/hermes/pull/226) covers a reconnect."),
            ],
            reviews: [
                Review(
                    id: "\(pullRequest.id)_r1", author: reviewer, state: .changesRequested,
                    body: "One question about when the reload runs.", submittedAt: opened.addingTimeInterval(6 * 3600),
                    reactions: [ReactionGroup(kind: .heart, count: 1, viewerHasReacted: false)]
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
                    comment(
                        "t1b", by: pullRequest.author, hours: 20,
                        "No. The first session has no earlier list to compare with, and a test covers it.",
                        reactions: [
                            ReactionGroup(kind: .thumbsUp, count: 1, viewerHasReacted: true),
                            ReactionGroup(kind: .laugh, count: 2, viewerHasReacted: false),
                        ]
                    ),
                ]),
                thread("t2", line: 106, resolved: true, [
                    comment("t2a", by: reviewer, hours: 5.5, "This comment is out of date."),
                ]),
                thread("t3", path: "Sources/StateKit/Polling.swift", line: 12, resolved: false, [
                    comment("t3a", by: reviewer, hours: 6, "Is five minutes short enough for a repository without a relay?"),
                ]),
                thread("t4", path: "Sources/StateKit/Polling.swift", from: 60, line: 62, resolved: false, [
                    comment(
                        "t4a", by: reviewer, hours: 5.2,
                        "Two things:\n\n- `Duration` can be negative, and `Timer` rejects a negative interval.\n- Name the constant:\n\n```swift\nlet attosecondsPerSecond = 1e18\n```"
                    ),
                ]),
                thread("t5", path: "Sources/StateKit/Polling.swift", line: 12, side: .left, resolved: false, [
                    comment("t5a", by: reviewer, hours: 5.8, "Two minutes was easy to reason about. What made it too short?"),
                ]),
            ]
        )
    }

    /// Returns the invented results that demo mode shows for every GitHub search. The first page has a merged
    /// pull request, a closed issue, and a repository. Show More adds a draft pull request, which is the last result.
    /// - Parameter loaded: The results that have loaded so far. Pass nil to get the first page.
    static func searchResults(after loaded: GitHubSearchResults?) -> GitHubSearchResults {
        let hermes = RepositoryRef(owner: "monalisa", name: "hermes")
        func hit(_ number: Int, _ kind: ItemHit.Kind, _ title: String, by author: String, daysAgo: Double) -> ItemHit {
            ItemHit(
                key: ItemKey(repository: hermes, number: number), kind: kind, title: title, author: author,
                updatedAt: .now.addingTimeInterval(-daysAgo * 86400)
            )
        }
        let first = [
            hit(198, .pullRequest(.merged), "Relay: keep the socket open in the background", by: "octocat", daysAgo: 12),
            hit(187, .issue(.closed), "The relay drops a delivery during a restart", by: "hubot", daysAgo: 20),
        ]
        let last = hit(171, .draftPullRequest, "Relay: compress large deliveries", by: "monalisa", daysAgo: 34)
        return GitHubSearchResults(
            items: ItemHits(hits: loaded == nil ? first : first + [last], totalCount: 3, nextCursor: loaded == nil ? "demo" : nil),
            repositories: [
                RepositoryHit(
                    ref: RepositoryRef(owner: "monalisa", name: "relay-notes"), isPrivate: false,
                    description: "How the relay signs, stores, and sends each delivery"
                ),
            ]
        )
    }

    /// Returns five invented open issues of `repository`, most recently updated first, each with
    /// its description and comments. The first comment of each issue has a reaction. The first
    /// issue has labels, an assignee, and a linked pull request.
    private static func demoIssues(
        in repository: RepositoryRef, now: Date, author: User, assignee: User
    ) -> [(issue: Issue, detail: IssueDetail)] {
        func label(_ name: String) -> GitHubLabel {
            let colors = ["bug": "d73a4a", "enhancement": "a2eeef", "documentation": "0075ca", "ios": "5319e7"]
            return GitHubLabel(name: name, color: colors[name] ?? "7057ff")
        }
        func issue(
            _ number: Int, _ title: String, labels: [String], hoursAgo: Double, body: String, comments: [String] = [],
            assignees: [User] = [], linked: [LinkedPullRequest] = []
        ) -> (issue: Issue, detail: IssueDetail) {
            let updated = now.addingTimeInterval(-hoursAgo * 3600)
            let opened = updated.addingTimeInterval(-5 * 86400)
            let issue = Issue(
                id: "I_\(number)", number: number, title: title, url: URL(string: "https://github.com/\(repository)/issues/\(number)")!,
                state: .open, author: author, labels: labels.map(label), commentCount: comments.count, createdAt: opened,
                updatedAt: updated, assignees: assignees, linkedPullRequests: linked
            )
            let detail = IssueDetail(body: body, reactions: [], comments: comments.enumerated().map { index, text in
                Comment(
                    id: "I_\(number)_c\(index)", databaseID: number * 100 + index, author: index.isMultiple(of: 2) ? assignee : author,
                    body: text, createdAt: opened.addingTimeInterval(Double(index + 1) * 7200),
                    reactions: index == 0 ? [ReactionGroup(kind: .thumbsUp, count: 2, viewerHasReacted: false)] : []
                )
            })
            return (issue, detail)
        }

        return [
            issue(
                231, "Review threads reload late after a relay delivery", labels: ["bug"], hoursAgo: 2,
                body: """
                    A reply on github.com shows in Hermes only after the next refresh.

                    1. Open a pull request that has a review thread.
                    2. Reply to the thread on github.com.
                    3. Hermes shows the reply up to a minute later.
                    """,
                comments: [
                    "The delivery names the thread, so the app can reload that thread alone.",
                    "That would fix it. Does it also cover a thread that someone resolves?",
                ],
                assignees: [assignee],
                linked: [
                    LinkedPullRequest(
                        repository: repository, number: 236, title: "Reload review threads when a delivery names them", state: .open,
                        headRefName: "branch-236"
                    ),
                ]
            ),
            issue(
                228, "List a stack's merged pull requests on the stack page", labels: ["enhancement", "ios"], hoursAgo: 8,
                body: "The stack page lists only the open pull requests. A merged one should stay listed.",
                comments: ["GitHub returns every member of a stack, so the page can list them all."]
            ),
            issue(
                221, "Go to definition for HCL", labels: ["enhancement"], hoursAgo: 27,
                body: "Go to definition finds nothing in a `.tf` file."
            ),
            issue(
                215, "Search in a check's log misses folded groups", labels: ["bug", "good first issue"], hoursAgo: 52,
                body: "A search finds no match inside a group that is folded.",
                comments: ["I can reproduce this.", "The search reads only the visible lines.", "A fix should unfold the group that has the match."]
            ),
            issue(209, "Document what the relay can read", labels: ["documentation"], hoursAgo: 120, body: ""),
        ]
    }

    /// Returns ten invented checks: eight jobs in three workflows, a check of another app that has a
    /// summary, and a legacy status. Their states match the rollup that `pullRequest`'s row shows.
    /// `DemoChecks` has the jobs' steps and logs, and the summary.
    private static func checks(of pullRequest: PullRequest) -> [Check] {
        let started = pullRequest.updatedAt.addingTimeInterval(-600)
        let names = [
            ("CI", "Compile and test", 412), ("CI", "Lint", 38), ("CI", "Relay checks", 95), ("CI", "iOS build", 301),
            ("Docs", "Links", 12), ("Docs", "Spelling", 9), ("CodeQL", "Analyze (swift)", 520), ("CodeQL", "Analyze (javascript)", 141),
        ]
        let jobs = names.enumerated().map { index, entry in
            let (workflow, name, seconds) = entry
            var status = CheckRun.Status.completed
            var conclusion: CheckRun.Conclusion? = .success
            var id = index + 1
            var started = started
            switch (pullRequest.checkState, index) {
            case (.failed, 0): (id, conclusion) = (DemoChecks.failedJob, .failure)
            case (.pending, 0):
                (id, status, conclusion) = (DemoChecks.runningJob, .inProgress, nil)
                started = .now.addingTimeInterval(-DemoChecks.runningSeconds)
            case (.pending, 3): (id, status, conclusion) = (DemoChecks.queuedJob, .queued, nil)
            default: break
            }
            return Check.run(CheckRun(
                databaseID: id, name: name, status: status, conclusion: conclusion,
                startedAt: status == .queued ? nil : started,
                completedAt: status == .completed ? started.addingTimeInterval(Double(seconds)) : nil,
                detailsURL: URL(string: "https://github.com/\(pullRequest.repository)/actions/runs/\(index + 1)"),
                appName: "GitHub Actions", workflow: .init(name: workflow, runID: workflow.count)
            ))
        }
        return jobs + [
            .run(CheckRun(
                databaseID: jobs.count + 1, name: "Bundle size", status: .completed, conclusion: .success, startedAt: started,
                completedAt: started.addingTimeInterval(24), detailsURL: URL(string: "https://example.com/bundle-size"),
                appName: "Size Report", workflow: nil
            )),
            .status(StatusContext(
                context: "preview", state: .success, targetURL: URL(string: "https://example.com/preview"),
                description: "The preview is ready"
            )),
        ]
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
            URLProtocol.registerClass(DemoChecks.self)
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

    /// Creates the app's `RelaysModel`. In demo mode, each launch starts without saved relays, and
    /// these screens add invented ones:
    /// - `relays` and `relay-badge` add a relay in each state that a row can show.
    /// - `relay-offer` adds two relays to ask about.
    /// - `notifications`, `notifications-denied`, and `notification-offer` add a relay that sends notifications.
    @MainActor
    static func relays() -> RelaysModel {
        guard isOn else { return RelaysModel() }
        let suite = "hermes-demo-relays"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)

        let accounts = ["monalisa", "acme", "octo-org", "hubot-org", "initech"]
        let published = accounts.map { account in
            PublishedRelay(
                account: account, isOrganization: account != "monalisa",
                tenant: RelayTenant(server: URL(string: "https://relay.example.invalid")!)!
            )
        }
        switch screen {
        case "relays", "relay-badge":
            let memberships = published.dropLast().map { RelayMembership(tenant: $0.tenant, app: nil, organization: $0.organization) }
            defaults.set(try? JSONEncoder().encode(memberships), forKey: Relays.key)
            let model = RelaysModel(defaults: defaults)
            let states: [RelayState] = [
                .connected(repositories: Set(["hermes", "hermes-playground"].map { RepositoryRef(owner: "monalisa", name: $0) })),
                .signedOut, .waiting(retryAt: .distantFuture, error: "The network connection was lost."), .gone,
            ]
            model.relays.fill(states: Dictionary(uniqueKeysWithValues: zip(memberships.map(\.id), states)))
            model.relays.decline(published[4].tenant)
            model.relays.found(published)
            return model
        case "relay-offer":
            let model = RelaysModel(defaults: defaults)
            model.relays.found(Array(published.prefix(2)))
            return model
        case "notifications", "notifications-denied", "notification-offer":
            let membership = RelayMembership(tenant: published[0].tenant, app: nil, organization: nil)
            defaults.set(try? JSONEncoder().encode([membership]), forKey: Relays.key)
            let model = RelaysModel(defaults: defaults)
            model.relays.fill(states: [membership.id: .connected(repositories: [])], sendsNotifications: [membership.id])
            return model
        default:
            return RelaysModel(defaults: defaults)
        }
    }

    /// Creates the app's `PushModel`. In demo mode, it starts with the choices of a new device, and these screens
    /// change it:
    /// - `notifications` turns notifications on.
    /// - `notifications-denied` turns them off in iOS's settings.
    @MainActor
    static func push(accounts: AccountsModel, relays: Relays, ignoreList: IgnoreList) -> PushModel {
        guard isOn else { return PushModel(accounts: accounts, relays: relays, ignoreList: ignoreList) }
        let suite = "hermes-demo-push"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let model = PushModel(accounts: accounts, relays: relays, ignoreList: ignoreList, defaults: defaults)
        switch screen {
        case "notifications": model.fill(permission: .allowed, isOn: true)
        case "notifications-denied": model.fill(permission: .denied, isOn: true)
        default: break
        }
        return model
    }

    /// The invented users that `HERMES_DEMO=1` signs in. Their tokens are not real, so GitHub rejects
    /// every request made with them.
    private static var demoUsers: [SignIn] {
        [("monalisa", 1), ("octocat", 2)].map { login, id in
            SignIn(
                login: login, userID: id, name: nil, avatarURL: URL(string: "https://github.com/\(login).png")!,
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
