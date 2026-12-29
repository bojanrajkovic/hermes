#if os(iOS) && DEBUG
extension Demo {
    /// The diff that every demo pull request shows. It is made of changes from this repository's
    /// history: modified Swift, TypeScript, and Markdown files, an added file that is long enough
    /// to scroll, a renamed file, a deleted file, and a lockfile whose diff GitHub didn't send. The
    /// lockfile is invented, and so are the diff's last two files, `Sources/StateKit/Polling.swift`
    /// and `plans/polling.md`. `repositoryFiles` has the whole text of those two files, which the
    /// demo needs to show a diff's hidden lines, a whole file, and a rendered Markdown file.
    static let diff = #"""
diff --git a/PROGRESS.md b/PROGRESS.md
index 258bb08..2a5e3db 100644
--- a/PROGRESS.md
+++ b/PROGRESS.md
@@ -24,7 +24,7 @@ What is built and works, and what is known not to work or is unverified.
 - The attention inbox, "Needs Your Attention": review requests, your pull requests that need action or can merge, new commits since your review, and mentions, ranked by reason. See [plans/attention-inbox.md](plans/attention-inbox.md).
 - Webhook forwarders, off by default: with "Get changes as they happen" on in Settings, a change in one of your own repositories, or in an organization you own and picked, shows in about two seconds. See [plans/webhooks.md](plans/webhooks.md).
 - Relay setup: "Set Up a Relay…" in Settings and in first-run setup takes an account the user owns, a relay server, and an invite code. It checks that the relay answers, opens GitHub to create the account's App, hands the App's secrets to the relay, and then offers the App's install page and the join link for members. Several accounts can each have a tenant. See [plans/relay-client.md](plans/relay-client.md).
-- Relay tenants: opening a `hermes://relay.join` link joins a tenant and signs in through the browser. Hermes tells the relay which organization a tenant belongs to, when it knows, so the relay can tell a member with no repository yet from someone outside it. Each tenant keeps a connection to its relay, and a change in a repository the tenant covers reloads its pull request, and the review threads or checks on screen, at once. Those repositories get no webhook forwarder. Settings shows each tenant's connection, when it last sent an event, and its relay's commit. Connections are logged at notice level, so `log show` keeps them, and each event at info level. See [plans/relay-client.md](plans/relay-client.md#checking-a-tenant).
+- Relay tenants: opening a `hermes://relay.join` link joins a tenant and signs in through the browser. Hermes tells the relay which organization a tenant belongs to, when it knows, so the relay can tell a member with no repository yet from someone outside it. Each tenant keeps a connection to its relay, and a change in a repository the tenant covers reloads its pull request, and the review threads or checks on screen, at once. Those repositories get no webhook forwarder. When a repository is renamed, deleted, archived, or transferred, Hermes reloads the account's repository list at once. Creating a repository or joining a team changes the repositories a tenant covers, and the relay closes the connection so Hermes reconnects. Hermes then reloads the repository list of each account that gained or lost a repository on that account's next refresh. Settings shows each tenant's connection, when it last sent an event, and its relay's commit. Connections are logged at notice level, so `log show` keeps them, and each event at info level. See [plans/relay-client.md](plans/relay-client.md#checking-a-tenant).
 - Applied payloads: a forwarder's or a relay's delivery about a pull request's title, labels, draft state, state, reviewers, or auto-merge changes its row at once with no request. New commits change the row at once and then load the rest. An edited description, a review request, a conversation comment, and a review show in the open pull request at once. So do a reply in a review thread, a thread being resolved or reopened, a commit status, and a check run. A delivery that arrives late does not undo a newer one, and a load that was running when a delivery was applied runs once more. Deliveries write to the store whether or not a screen is up, so a tab opened later shows them. A delivery about a plain issue reloads that issue and its repository's issue list, not the whole account. See [plans/webhooks.md](plans/webhooks.md).
 - Relay discovery: an owner can publish a tenant as `hermes-relay.json` in the account's `.github-private` repository, after confirming. Publish is on the tenant's row in Settings, also for a tenant the owner joined by a link. Hermes looks there once a launch for each of the viewer's accounts and offers a tenant it finds, so members need no join link. A tenant turned down is not asked about again, and Settings lists it with a Connect button.
 - Ignored repositories: a list in Settings, picked from the repositories Hermes has loaded. Their pull requests leave every list, the sidebar, and ⌘K. `HERMES_SHOW_IGNORED=1` switches the list off for one run.
@@ -166,7 +166,8 @@ What is built and works, and what is known not to work or is unverified.
   can sign in through the tenant's App in the browser and open a socket, which
   the relay closes after eight hours. It sends each delivery, unchanged, to the
   sockets of the users who can see its repository, and closes every socket
-  when a delivery says someone's access changed. A user who can see no
+  when a delivery says someone's access changed. For a `repository`
+  event, it sends the delivery first and then closes every socket. A user who can see no
   repository keeps their socket, unless GitHub says they are outside the
   organization Hermes names. A workflow attests the
   bundle and deploys it, and another checks hourly that the script Cloudflare
diff --git a/Sources/Hermes/Relays.swift b/Sources/Hermes/Relays.swift
index 7f04bb0..3979677 100644
--- a/Sources/Hermes/Relays.swift
+++ b/Sources/Hermes/Relays.swift
@@ -100,6 +100,13 @@ final class Relays {
     /// A connection the relay closed for a re-check sooner than this counts as a failure.
     static let quickRecheck: TimeInterval = 5
 
+    /// Returns the owners of the repositories that appear in only one of the two sets. A
+    /// repository that the user gained or lost access to appears in one set, and a renamed
+    /// repository appears in both under different names.
+    static func owners(changedFrom before: Set<RepositoryRef>, to after: Set<RepositoryRef>) -> Set<String> {
+        Set(before.symmetricDifference(after).map(\.owner))
+    }
+
     /// Setting up a tenant: Hermes sends the owner to GitHub to create an App, GitHub sends
     /// them back with a code, and Hermes hands the App's secrets to the relay.
     struct Setup {
@@ -150,11 +157,16 @@ final class Relays {
     private(set) var published: [PublishedRelay] = []
     /// Called for each webhook delivery a relay sends.
     @ObservationIgnored var onEvent: (RelayEvent) -> Void = { _ in }
+    /// Called with the accounts whose repositories changed since the tenant's last session.
+    @ObservationIgnored var onRepositoriesChanged: (Set<String>) -> Void = { _ in }
 
     @ObservationIgnored private var connections: [String: RelayConnection] = [:]
     /// When each tenant's connection started, which also tells it from an earlier one.
     @ObservationIgnored private var startedAt: [String: Date] = [:]
     @ObservationIgnored private var failures: [String: Int] = [:]
+    /// Each tenant's repositories as of its last session. It's kept apart from `states`
+    /// because a restarting connection resets the tenant's state to `.connecting`.
+    @ObservationIgnored private var lastRepositories: [String: Set<RepositoryRef>] = [:]
     /// A sign-in the browser has not come back from.
     private struct SignIn {
         let tenantID: String
@@ -465,7 +477,15 @@ final class Relays {
             if !RelayKeychain.set(refreshToken: session.refreshToken, for: membership.tenant) {
                 Self.log.error("the Keychain refused the token of tenant \(membership.id.prefix(8), privacy: .public)")
             }
-            states[membership.id] = .connected(repositories: Set(session.repositories))
+            let repositories = Set(session.repositories)
+            states[membership.id] = .connected(repositories: repositories)
+            // When access may have changed, such as after a repository is created, the relay closes every socket.
+            // The new session lists the repositories that GitHub now lets this user see, so comparing it with
+            // the last list finds the change.
+            if let before = lastRepositories[membership.id], before != repositories {
+                onRepositoriesChanged(Self.owners(changedFrom: before, to: repositories))
+            }
+            lastRepositories[membership.id] = repositories
             Self.log.notice("tenant \(membership.id.prefix(8), privacy: .public) covers \(session.repositories.count) repositories")
         case .event(let event):
             lastEvents[membership.id] = .now
diff --git a/Sources/StateKit/GitHubStore+Loading.swift b/Sources/StateKit/GitHubStore+Loading.swift
index 28d14ad..bdf7634 100644
--- a/Sources/StateKit/GitHubStore+Loading.swift
+++ b/Sources/StateKit/GitHubStore+Loading.swift
@@ -53,6 +53,12 @@ extension GitHubStore {
         }
     }
 
+    /// Makes the account's next refresh load its repositories, as ⌘R does. When a refresh is
+    /// already running, the refresh after it loads them.
+    public func markRepositoriesStale(_ login: String) {
+        accounts[login]?.repositoriesTriedAt = nil
+    }
+
     /// Reloads when the lists are older than a few seconds, for app activation.
     public func refreshIfStale(_ login: String) async {
         if let lastRefresh = lists(of: login).lastRefresh, Date.now.timeIntervalSince(lastRefresh) < 10 { return }
diff --git a/Sources/StateKit/GitHubStore.swift b/Sources/StateKit/GitHubStore.swift
new file mode 100644
index 0000000..e3c6500
--- /dev/null
+++ b/Sources/StateKit/GitHubStore.swift
@@ -0,0 +1,165 @@
+import Foundation
+import GitHubKit
+
+/// Everything Hermes knows about GitHub, one copy of each fact. Every window and screen
+/// reads from here, so two views of the same fact can't disagree.
+///
+/// Records live in tables keyed by identity: pull requests and issues by `ItemKey`,
+/// repositories by `RepositoryRef`. An account's lists hold keys into those tables, so a
+/// pull request that two lists show is one record.
+///
+/// Fetches write here and nowhere else. When two fetches return the same fact, the one that
+/// started later wins (`Stamped`).
+@Observable
+@MainActor
+public final class GitHubStore {
+    public static let issuePageSize = 30
+    /// How often a poll loop wakes up. Each tick refreshes only what is due.
+    public static let tick: Duration = .seconds(15)
+
+    let client: GitHubClient
+
+    public internal(set) var pullRequests: [ItemKey: PullRequest] = [:]
+    public internal(set) var issues: [ItemKey: Issue] = [:]
+    public internal(set) var repositories: [RepositoryRef: Stamped<Repository>] = [:]
+    public internal(set) var accounts: [String: AccountLists] = [:]
+    public internal(set) var issueLists: [RepositoryRef: IssueList] = [:]
+
+    /// The webhook payloads put into rows. A load reads it before and after asking GitHub,
+    /// to tell whether a row took a payload meanwhile.
+    @ObservationIgnored var applied = AppliedPayloads()
+
+    /// The pull requests an account's windows show, most important first. Each refresh loads
+    /// these again by ID, because GitHub's search can trail a change by a minute.
+    @ObservationIgnored public var watched: (String) -> [ItemKey] = { _ in [] }
+    /// Whether Hermes is the active app. Polls run every tick while it is.
+    @ObservationIgnored public var isActive: () -> Bool = { true }
+    /// How long a poll waits between refreshes while Hermes is in the background.
+    @ObservationIgnored public var backgroundInterval: TimeInterval = 60
+
+    @ObservationIgnored private var scheduler: Scheduler?
+
+    public init(client: GitHubClient, tick: Duration = GitHubStore.tick) {
+        self.client = client
+        scheduler = Scheduler(tick: tick) { [weak self] interest in await self?.poll(interest) }
+    }
+
+    // MARK: Interests
+
+    /// Keeps `interest` fresh until the calling task is cancelled. Two callers showing the
+    /// same interest share one poll.
+    public func showing(_ interest: Interest) async {
+        await scheduler?.showing(interest)
+    }
+
+    /// The interests being polled now.
+    var polling: Set<Interest> { scheduler?.polling ?? [] }
+
+    private func poll(_ interest: Interest) async {
+        switch interest {
+        case .account(let login):
+            guard shouldRefresh(
+                isActive: isActive(), lastAttempt: accounts[login]?.lastAttempt,
+                backgroundInterval: backgroundInterval, now: .now
+            ) else { return }
+            await refresh(login)
+        }
+    }
+
+    // MARK: Lookups
+
+    public func lists(of login: String) -> AccountLists {
+        accounts[login] ?? AccountLists()
+    }
+
+    /// The account's open pull requests, newest first.
+    public func openPullRequests(of login: String) -> [PullRequest] {
+        lists(of: login).openPullRequests.compactMap { pullRequests[$0] }
+    }
+
+    /// The account's repositories, most recently pushed first.
+    public func repositories(of login: String) -> [Repository] {
+        lists(of: login).repositories.compactMap { repositories[$0]?.value }
+    }
+
+    /// What the attention inbox ranks by, with the head branches of pull requests Hermes saw merge.
+    public func attention(of login: String) -> AttentionSignals {
+        var signals = lists(of: login).signals
+        signals.mergedBranches = Set(pullRequests.values.filter { $0.state == .merged }.map {
+            ItemBranch(repository: $0.repository, name: $0.headRefName)
+        })
+        return signals
+    }
+
+    public func pullRequest(_ key: ItemKey) -> PullRequest? { pullRequests[key] }
+
+    public func issue(_ key: ItemKey) -> Issue? { issues[key] }
+
+    /// The members of `pullRequest`'s stack in its account's open list, bottom first. Empty when
+    /// it is not in a stack. The open list decides what is open, as it does for every list.
+    public func stack(of pullRequest: PullRequest) -> [PullRequest] {
+        guard let stackID = pullRequest.stack?.stackID else { return [] }
+        return openPullRequests(of: pullRequest.repository.owner)
+            .filter { $0.stack?.stackID == stackID }
+            .sorted { ($0.stack?.position ?? 0) < ($1.stack?.position ?? 0) }
+    }
+
+    /// Every pull request held, open ones first, for matching a webhook event. A closed pull
+    /// request can share its head commit with an open one, and the open one is the one on screen.
+    public var heldPullRequests: [PullRequest] {
+        let all = Array(pullRequests.values)
+        return all.filter { $0.state == .open } + all.filter { $0.state != .open }
+    }
+
+    /// Open issues across all pages. Nil until a repository load or an issue page reports it.
+    public func openIssueCount(of repository: RepositoryRef) -> Int? {
+        repositories[repository]?.value.openIssueCount
+    }
+
+    /// The loaded issues of a repository's list, most recently updated first.
+    public func listedIssues(of repository: RepositoryRef) -> [Issue] {
+        issueList(of: repository).keys.compactMap { issues[$0] }
+    }
+
+    public func issueList(of repository: RepositoryRef) -> IssueList {
+        issueLists[repository] ?? IssueList()
+    }
+
+    // MARK: Writes
+
+    /// Keeps a pull request or issue loaded by number.
+    public func store(_ item: FetchedItem, for key: ItemKey) {
+        switch item {
+        case .pullRequest(let pullRequest): pullRequests[key] = pullRequest
+        case .issue(let issue): issues[key] = issue
+        }
+    }
+
+    /// Takes a repository from a fetch that started at `startedAt`, unless a later fetch already wrote it.
+    func store(_ repository: Repository, startedAt: Date) {
+        if repositories[repository.ref]?.write(repository, startedAt: startedAt) == nil {
+            repositories[repository.ref] = Stamped(repository, fetchedAt: startedAt)
+        }
+    }
+
+    /// Loads one pull request or issue again and replaces its record.
+    public func refetch(_ key: ItemKey) async {
+        while true {
+            let before = applied
+            guard let item = try? await client.item(key) else { return }
+            // A payload the row took while GitHub answered is newer than the answer, so the row loads once more.
+            guard !applied.rows(since: before).contains(key) else { continue }
+            return store(item, for: key)
+        }
+    }
+
+    /// Puts the fields of a webhook's `pull_request` payload into the pull request's record.
+    ///
+    /// - Returns: False when the payload is older than the last one the record took, and
+    ///   changed nothing.
+    public func apply(_ fields: PullRequestFields, to key: ItemKey) -> Bool {
+        guard let held = pullRequests[key], applied.take(fields, for: key) else { return false }
+        pullRequests[key] = held.applying(fields)
+        return true
+    }
+}
diff --git a/Sources/Hermes/PullRequestChanges.swift b/Sources/StateKit/PullRequestChanges.swift
similarity index 75%
rename from Sources/Hermes/PullRequestChanges.swift
rename to Sources/StateKit/PullRequestChanges.swift
index 1c9f5a8..2cf0bf3 100644
--- a/Sources/Hermes/PullRequestChanges.swift
+++ b/Sources/StateKit/PullRequestChanges.swift
@@ -1,3 +1,4 @@
+import Foundation
 import GitHubKit
 
 /// Folds a refresh's changes into an account's open pull request list.
@@ -16,14 +17,6 @@ enum PullRequestChanges {
         return byID.values.sorted { ($0.createdAt, $0.number) > ($1.createdAt, $1.number) }
     }
 
-    /// Every pull request held, one copy each, as its row shows it: the open list, then the
-    /// ones loaded by number that are not in it. A pull request opened by number can join the
-    /// open list later, and its copy loaded by number then keeps an old head commit.
-    static func held(listed: [PullRequest], fetched: [ItemKey: PullRequest]) -> [PullRequest] {
-        let keys = Set(listed.map(\.key))
-        return listed + fetched.values.filter { !keys.contains($0.key) }
-    }
-
     /// The most a refresh loads again by ID: 4 requests, so about 4 points and 5 seconds.
     static let watchLimit = 100
 
diff --git a/Tests/HermesTests/Support.swift b/Tests/HermesTests/Support.swift
deleted file mode 100644
index 8fecc7f..0000000
--- a/Tests/HermesTests/Support.swift
+++ /dev/null
@@ -1,40 +0,0 @@
-import Foundation
-import GitHubKit
-@testable import Hermes
-
-let widgets = RepositoryRef(owner: "octocat", name: "widgets")
-let tools = RepositoryRef(owner: "octocat", name: "tools")
-
-func user(_ login: String, bot: Bool = false) -> User {
-    User(login: login, avatarURL: URL(string: "https://example.com/\(login).png")!, isBot: bot)
-}
-
-func pullRequest(
-    _ number: Int, in repository: RepositoryRef = widgets, title: String = "A pull request", author: User? = user("octocat"),
-    draft: Bool = false, checks: ChecksRollup? = .passed, stack: StackEntry? = nil, created: Date = .distantPast,
-    review: ReviewDecision? = nil, mergeable: MergeableState = .mergeable, head: String = "abc", base: String = "main",
-    requested: [Reviewer] = [], reviewed: String? = nil
-) -> PullRequest {
-    PullRequest(
-        id: "PR_\(repository.name)_\(number)", number: number, title: title,
-        url: URL(string: "https://github.com/\(repository)/pull/\(number)")!, repository: repository, author: author,
-        isDraft: draft, createdAt: created, updatedAt: .distantPast, headRefName: "branch-\(number)",
-        baseRefName: base, headOID: head, reviewDecision: review, additions: 1, deletions: 1, changedFileCount: 1,
-        mergeable: mergeable, labels: [], checkState: checks, stack: stack, closingIssueNumbers: [],
-        requestedReviewers: requested, viewerReviewedCommit: reviewed
-    )
-}
-
-func issue(_ number: Int, title: String) -> Issue {
-    Issue(
-        id: "I_\(number)", number: number, title: title, url: URL(string: "https://github.com/octocat/widgets/issues/\(number)")!,
-        state: .open, author: user("octocat"), labels: [], commentCount: 0, createdAt: .distantPast, updatedAt: .distantPast,
-        assignees: [], linkedPullRequests: []
-    )
-}
-
-func repository(_ ref: RepositoryRef, issues: Int = 0) -> Repository {
-    Repository(
-        ref: ref, url: URL(string: "https://github.com/\(ref)")!, isPrivate: false, openIssueCount: issues
-    )
-}
diff --git a/relay/pnpm-lock.yaml b/relay/pnpm-lock.yaml
--- a/relay/pnpm-lock.yaml
+++ b/relay/pnpm-lock.yaml
Diff omitted +2310 -1962
diff --git a/relay/src/delivery.ts b/relay/src/delivery.ts
index 2f0badb..b990341 100644
--- a/relay/src/delivery.ts
+++ b/relay/src/delivery.ts
@@ -10,8 +10,12 @@ const Routing = z.object({
 export type DeliveryAction =
   /** Send the delivery to the sessions that can see this repository. */
   | { action: "forward"; repository: number }
-  /** Someone's access may have changed: close every socket so each client is checked again. */
-  | { action: "recheck" }
+  /**
+   * Someone's access may have changed: close every socket so each client is checked again.
+   * For a `repository` event, the tenant first forwards the delivery to the sockets whose user
+   * can see `repository`, so Hermes reloads the account's repository list.
+   */
+  | { action: "recheck"; repository?: number }
   /** The App was uninstalled: delete the tenant. */
   | { action: "delete" }
   | { action: "ignore" };
@@ -40,12 +44,18 @@ export function classifyDelivery(event: string, body: string): DeliveryAction {
     return payload.action === "deleted" ? { action: "delete" } : { action: "ignore" };
   }
 
+  const repository = payload.repository?.id;
+
+  if (event === "repository" && repository !== undefined) {
+    return { action: "recheck", repository };
+  }
+
   if (accessEvents.has(event)) {
     return { action: "recheck" };
   }
 
-  if (payload.repository !== null && payload.repository !== undefined) {
-    return { action: "forward", repository: payload.repository.id };
+  if (repository !== undefined) {
+    return { action: "forward", repository };
   }
 
   return { action: "ignore" };
diff --git a/relay/tests/delivery.test.ts b/relay/tests/delivery.test.ts
index aa9bbcd..6fdcff3 100644
--- a/relay/tests/delivery.test.ts
+++ b/relay/tests/delivery.test.ts
@@ -19,7 +19,6 @@ describe("classifyDelivery", () => {
     "member",
     "membership",
     "organization",
-    "repository",
     "team",
     "team_add",
   ])("re-checks access on %s", (event) => {
@@ -28,6 +27,22 @@ describe("classifyDelivery", () => {
     });
   });
 
+  it.each(["created", "deleted", "renamed", "archived", "transferred"])(
+    "forwards a repository %s event before re-checking access",
+    (action) => {
+      expect(classifyDelivery("repository", body({ action, repository }))).toEqual({
+        action: "recheck",
+        repository: 7,
+      });
+    },
+  );
+
+  it("re-checks access on a repository event without a repository ID", () => {
+    expect(classifyDelivery("repository", body({ action: "deleted" }))).toEqual({
+      action: "recheck",
+    });
+  });
+
   it("deletes the tenant when the App is uninstalled", () => {
     expect(classifyDelivery("installation", body({ action: "deleted" }))).toEqual({
       action: "delete",
diff --git a/Sources/StateKit/Polling.swift b/Sources/StateKit/Polling.swift
index b8a437a..9451d40 100644
--- a/Sources/StateKit/Polling.swift
+++ b/Sources/StateKit/Polling.swift
@@ -8,8 +8,8 @@ import GitHubKit
 public struct PollingSchedule: Sendable {
     /// The wait after a refresh that found a change.
     public static let shortest: Duration = .seconds(15)
-    /// The longest wait.
-    public static let longest: Duration = .seconds(120)
+    /// The longest wait, which a quiet repository reaches after a few refreshes.
+    public static let longest: Duration = .seconds(300)
 
     public let repository: RepositoryRef
     private var wait = PollingSchedule.shortest
@@ -57,7 +57,8 @@ extension Duration {
         Int(components.seconds)
     }
 
+    /// The time interval that `Timer` and `Date` take.
     var timeInterval: TimeInterval {
-        TimeInterval(components.seconds)
+        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
     }
 }
diff --git a/plans/polling.md b/plans/polling.md
index 54c20ba..6a4b7f2 100644
--- a/plans/polling.md
+++ b/plans/polling.md
@@ -6,15 +6,17 @@ webhook forwarder reports most changes within seconds, and polling finds the res
 ## Schedule
 
 Each repository has its own wait between refreshes. A refresh that finds a change sets the
-wait to 15 seconds. Each refresh that finds nothing doubles the wait, up to 2 minutes.
+wait to 15 seconds. Each refresh that finds nothing doubles the wait, up to 5 minutes.
+Opening a repository starts its schedule over.
 
 ```mermaid
 flowchart LR
     Refresh --> Changed{Changed?}
     Changed -- yes --> Short[Wait 15 s]
     Changed -- no --> Double[Double the wait]
+    Double --> Cap[At most 5 min]
     Short --> Refresh
-    Double --> Refresh
+    Cap --> Refresh
 ```
 
 ## Limits
@@ -22,6 +24,6 @@ flowchart LR
 | Wait | When |
 | --- | --- |
 | 15 seconds | After a refresh that found a change |
-| 2 minutes | After about three quiet refreshes |
+| 5 minutes | After about five quiet refreshes |
 
 The app stops polling a repository while a relay covers it.
"""#
}

extension Demo {
    /// Files that stand in for the rest of the demo pull request's repository. They define and
    /// use `Demo.identifier`, so the definition sheet shows a definition from outside the diff
    /// and a list of references.
    static let repositoryFiles = [
        "Sources/GitHubKit/Repository.swift": """
            import Foundation

            /// A repository's owner and name, written as `owner/name`.
            public struct RepositoryRef: Hashable, Sendable, Codable, CustomStringConvertible {
                public let owner: String
                public let name: String

                public init(owner: String, name: String) {
                    self.owner = owner
                    self.name = name
                }

                /// Parses `owner/name`. Returns nil for any other shape.
                public init?(_ text: String) {
                    let parts = text.split(separator: "/")
                    guard parts.count == 2 else { return nil }
                    self.init(owner: String(parts[0]), name: String(parts[1]))
                }

                public var description: String { "\\(owner)/\\(name)" }
            }

            """,
        "Sources/GitHubKit/PullRequest.swift": """
            import Foundation

            public struct PullRequest: Identifiable, Sendable {
                public let id: String
                public let number: Int
                public let repository: RepositoryRef
            }

            """,
        "Sources/StateKit/RepositoryLists.swift": """
            import GitHubKit

            /// Groups pull requests by the repository they belong to.
            func grouped(_ pullRequests: [PullRequest]) -> [RepositoryRef: [PullRequest]] {
                Dictionary(grouping: pullRequests, by: \\.repository)
            }

            """,
        // The whole text of the new versions of two changed files, so their diffs can show
        // hidden lines and the rendered Markdown.
        "Sources/StateKit/Polling.swift": #"""
            import Foundation
            import GitHubKit

            /// Decides how long the app waits between two refreshes of a repository's pull requests.
            ///
            /// A repository that changed a moment ago is likely to change again, so the app asks about
            /// it often. Each refresh that finds nothing new doubles the wait, up to `longest`.
            public struct PollingSchedule: Sendable {
                /// The wait after a refresh that found a change.
                public static let shortest: Duration = .seconds(15)
                /// The longest wait, which a quiet repository reaches after a few refreshes.
                public static let longest: Duration = .seconds(300)

                public let repository: RepositoryRef
                private var wait = PollingSchedule.shortest
                private var quietRefreshes = 0

                public init(repository: RepositoryRef) {
                    self.repository = repository
                }

                /// The wait before the next refresh.
                public var next: Duration { wait }

                /// Whether the repository has been quiet long enough to wait the longest time.
                public var isIdle: Bool { wait == Self.longest }

                /// Records the result of a refresh.
                ///
                /// - Parameter changed: Whether the refresh found a pull request that changed.
                public mutating func record(changed: Bool) {
                    if changed {
                        wait = Self.shortest
                        quietRefreshes = 0
                    } else {
                        quietRefreshes += 1
                        wait = min(wait * 2, Self.longest)
                    }
                }

                /// Starts over with the shortest wait. The app calls it when the user opens the repository.
                public mutating func reset() {
                    wait = Self.shortest
                    quietRefreshes = 0
                }
            }

            extension PollingSchedule: CustomStringConvertible {
                public var description: String {
                    "\(repository) every \(wait.formatted()) after \(quietRefreshes) quiet refreshes"
                }
            }

            extension Duration {
                /// The duration in whole seconds, rounded down.
                var wholeSeconds: Int {
                    Int(components.seconds)
                }

                /// The time interval that `Timer` and `Date` take.
                var timeInterval: TimeInterval {
                    TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
                }
            }

            """#,
        "plans/polling.md": #"""
            # Polling

            Hermes asks GitHub about each repository's pull requests on a schedule. A relay or a
            webhook forwarder reports most changes within seconds, and polling finds the rest.

            ## Schedule

            Each repository has its own wait between refreshes. A refresh that finds a change sets the
            wait to 15 seconds. Each refresh that finds nothing doubles the wait, up to 5 minutes.
            Opening a repository starts its schedule over.

            ```mermaid
            flowchart LR
                Refresh --> Changed{Changed?}
                Changed -- yes --> Short[Wait 15 s]
                Changed -- no --> Double[Double the wait]
                Double --> Cap[At most 5 min]
                Short --> Refresh
                Cap --> Refresh
            ```

            ## Limits

            | Wait | When |
            | --- | --- |
            | 15 seconds | After a refresh that found a change |
            | 5 minutes | After about five quiet refreshes |

            The app stops polling a repository while a relay covers it.

            """#,
    ]
}
#endif
