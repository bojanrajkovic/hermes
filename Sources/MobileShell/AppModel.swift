#if os(iOS)
import AccountsUI
import DiffUI
import Foundation
import GitHubKit
import os
import RepoKit
import StateKit

private let log = Logger(subsystem: "com.coderinserepeat.hermes", category: "store")

/// The iOS app's state that outlives a view: who is signed in, and the current user's GitHub
/// state. It's the iOS counterpart of the Mac's `AppStore`.
@Observable @MainActor
final class AppModel {
    /// The app's only instance. Every scene reads it, and it stays the same instance when
    /// SwiftUI creates `RootView` again.
    static let shared = AppModel()

    let accounts: AccountsModel
    /// The current user's state. Nil while nobody is signed in.
    private(set) var user: UserModel?
    /// The ignored repositories. All signed-in users share this list.
    private let ignoreList: IgnoreList
    /// The relay tenants. All signed-in users share them.
    let relays: RelaysModel
    let push: PushModel

    private init() {
        KeychainStorage.moveToSharedGroup()
        ignoreList = Demo.isOn
            ? IgnoreList(defaults: UserDefaults(suiteName: "hermes-demo")!, cloud: nil)
            : IgnoreList(defaults: .standard, cloud: NSUbiquitousKeyValueStore.default)
        #if DEBUG
        accounts = Demo.accounts()
        relays = Demo.relays()
        push = Demo.push(accounts: accounts, relays: relays.relays, ignoreList: ignoreList)
        #else
        accounts = AccountsModel()
        relays = RelaysModel()
        push = PushModel(accounts: accounts, relays: relays.relays, ignoreList: ignoreList)
        #endif
        relays.relays.onEvent = { [weak self] in self?.user?.updates.apply($0) }
        relays.relays.onRepositoriesChanged = { [weak self] owners in
            for owner in owners { self?.user?.github.markRepositoriesStale(owner) }
        }
        relays.relays.currentLogin = { [weak self] in self?.accounts.currentLogin }
        accounts.onSignOut = { [weak self] login in
            guard let self else { return }
            relays.signedOut(login, stillSignedIn: accounts.signIns.map(\.login))
        }
        push.user = { [weak self] in self?.user }
        push.saveSnapshot = { [weak self] in await self?.saveSnapshot() }
        userChanged()
    }

    /// Updates `user` to match the accounts model's current user. Call it when that user
    /// changes. It creates a new `UserModel` for each user, so one user's lists never show for
    /// another user.
    func userChanged() {
        guard accounts.currentLogin != user?.login else { return }
        // The cache contains the previous user's lists, so delete it when that user signs out or the app shows another user.
        // Delete the repository archives too, because they contain code from repositories that the previous user can read.
        if let user, !Demo.isOn {
            try? FileManager.default.removeItem(at: StoreSnapshot.url)
            try? FileManager.default.removeItem(at: ArchiveCache.defaultRoot)
            push.choices.forgetStates(of: user.login)
        }
        if let login = accounts.currentLogin, let client = accounts.client {
            let user = UserModel(login: login, client: client, ignoreList: ignoreList)
            self.user = user
            Task { await user.loadOwners() }
        } else {
            user = nil
        }
    }

    /// Saves the current user's store for the next launch. Call it when the app goes to the
    /// background, and after a refresh there, because iOS can end a background app without notifying it.
    func saveSnapshot() async {
        guard !Demo.isOn, let snapshot = user?.github.snapshot() else { return }
        // The write is atomic, so the file still contains the previous snapshot if iOS suspends the app before the write finishes.
        await Task.detached(priority: .utility) {
            do {
                try snapshot.write(to: StoreSnapshot.url)
            } catch {
                log.error("snapshot not saved: \(error, privacy: .public)")
            }
        }.value
    }
}

/// One signed-in user's state: their GitHub store, the owners they can pick, the owner whose
/// lists show, and the pull request or issue that each tab has open.
@Observable @MainActor
final class UserModel {
    let login: String
    /// Everything the app has loaded from GitHub as this user.
    let github: GitHubStore
    let ignoreList: IgnoreList
    /// Applies relay events to the store, and drops an event for an owner whose lists aren't showing.
    @ObservationIgnored private(set) lazy var updates = WebhookUpdates(store: github) { [weak self] in $0 == self?.owner }
    /// The user's profile with their organizations. Nil until it loads.
    private(set) var viewer: ViewerProfile?
    /// The login of the owner whose lists show: the user, or one of the user's organizations.
    /// Setting a different owner saves the login for the next launch and closes the item that
    /// each tab has open.
    var owner: String {
        didSet {
            guard owner != oldValue else { return }
            defaults.set(owner, forKey: ownerKey)
            open = [:]
        }
    }
    /// The pull request or issue that each tab has open. When a tab opens another item or closes
    /// its item, the tab's changed files close too.
    var open: [AppTab: ItemKey] = [:] {
        didSet {
            for (tab, shown) in files where open[tab] != shown.pullRequest { files[tab] = nil }
            openFilesChanged()
        }
    }
    /// The tab on screen.
    @ObservationIgnored var shownTab = AppTab.inbox
    /// The repositories that the user collapsed in the Inbox. A repository collapsed under one
    /// filter is collapsed under all of them until the app quits.
    var collapsedRepositories: Set<RepositoryRef> = []
    /// The pull request whose stack page should open next. A stack link sets this. The pull
    /// request's page pushes the stack page, then clears this.
    var linkedStack: ItemKey?
    /// The changed files that each tab shows, for the pull request that the tab has open.
    var files: [AppTab: ChangedFiles] = [:]
    /// The unpacked archives of the repositories whose pull requests the user opened. Go to
    /// Definition searches them.
    let archives: ArchiveCache
    /// The changed files of the pull request that each tab has open, whether or not the tab
    /// shows them. The pull request's page and its files read the review from the same
    /// instance, so the pending comments have one model.
    private(set) var openFiles: [AppTab: ChangedFiles] = [:]

    /// The unsent comment of each pull request and issue that the user opened.
    @ObservationIgnored private var commentDrafts: [ItemKey: CommentDraft] = [:]
    private let client: GitHubClient
    private let defaults: UserDefaults
    @ObservationIgnored private var isLoadingOwners = false
    private var ownerKey: String { "selectedOwner.\(login)" }
    /// The user defaults key of a dictionary that maps a pull request's ID to the time of the
    /// user's last visit to its files.
    private var visitsKey: String { "filesVisits.\(login)" }

    /// The owners the user can pick: the user, then their organizations. Empty until the
    /// user's profile loads.
    var owners: [Account] { viewer?.accounts ?? [] }

    /// The selected owner's login when the lists show an organization, and an empty string when
    /// they show the user's own lists. Screens show this login as a subtitle, so the subtitle
    /// appears only for an organization.
    var organization: String { owner == login ? "" : owner }

    /// The selected owner's open pull requests, without those in ignored repositories.
    var pullRequests: [PullRequest] {
        let ignored = ignoreList.inForce
        return github.openPullRequests(of: owner).filter { !ignored.contains($0.repository) }
    }
    /// The selected owner's repositories, without the ignored ones.
    var repositories: [Repository] {
        let ignored = ignoreList.inForce
        return github.repositories(of: owner).filter { !ignored.contains($0.ref) }
    }

    /// - Parameters:
    ///   - client: Sends requests as `login`.
    ///   - defaults: Stores the selected owner.
    init(login: String, client: GitHubClient, ignoreList: IgnoreList, defaults: UserDefaults = .standard) {
        self.login = login
        self.ignoreList = ignoreList
        self.client = client
        self.defaults = defaults
        github = GitHubStore(client: client)
        owner = defaults.string(forKey: "selectedOwner.\(login)") ?? login
        archives = ArchiveCache { repository, commit, progress in
            try await client.downloadArchive(repository: RepositoryRef(owner: repository.owner, name: repository.name), commit: commit, progress: progress)
        }

        // `signedIn(as:)` clears a restored snapshot that belongs to another user.
        if !Demo.isOn { github.restore(from: StoreSnapshot.url) }
        github.signedIn(as: login)
        github.watched = { [weak self] owner in self?.watched(in: owner) ?? [] }

        #if DEBUG
        if Demo.isOn { Demo.fill(github, viewer: login) }
        if ["pull-request", "timeline", "review"].contains(Demo.screen) || Demo.showsChecks || Demo.showsFiles {
            open[.inbox] = github.lists(of: owner).openPullRequests.first
        }
        if Demo.showsFiles, let pullRequest = open[.inbox].flatMap({ github.pullRequest($0) }) {
            showFiles(of: pullRequest, in: .inbox)
        }
        // The demo's first pull request has no failed or running check.
        if let state = ["check": ChecksRollup.failed, "check-steps": .pending][Demo.screen ?? ""] {
            open[.inbox] = github.openPullRequests(of: owner).first { $0.checkState == state }?.key
        }
        if Demo.screen == "stack" { open[.inbox] = github.openPullRequests(of: owner).first { $0.stack != nil }?.key }
        if Demo.screen == "issue" { open[.repositories] = github.issueLists.values.first?.keys.first }
        // A property's `didSet` doesn't run in an initializer.
        openFilesChanged()
        #endif
    }

    /// Makes `openFiles` match `open`. It stores the new pull request's files for a tab that
    /// opened another pull request, and removes the files of a tab that closed its pull request.
    private func openFilesChanged() {
        for tab in Set(open.keys).union(openFiles.keys) where openFiles[tab]?.pullRequest != open[tab] {
            // The store contains every pull request that the user opens from a list or a link.
            openFiles[tab] = open[tab].flatMap { github.pullRequest($0) }.map(sharedFiles)
        }
    }

    /// Returns the changed files of `pullRequest`, creating them on first use. Two tabs that
    /// have the same pull request open share one instance, so only one model writes the file
    /// that stores the pending review.
    private func sharedFiles(of pullRequest: PullRequest) -> ChangedFiles {
        openFiles.values.first { $0.pullRequest == pullRequest.key } ?? changedFiles(of: pullRequest)
    }

    /// Looks up when the user last visited the files of `pullRequest`. Nil before the first visit.
    private func lastFilesVisit(of pullRequest: PullRequest) -> Date? {
        #if DEBUG
        // The invented visit is between the two comments of the demo's open thread, so the later comment is new.
        if Demo.isOn { return pullRequest.createdAt.addingTimeInterval(12 * 3600) }
        #endif
        return filesVisits[pullRequest.id]
    }

    /// The directory for this user's unsent text.
    private var draftsRoot: URL {
        #if DEBUG
        if Demo.isOn { return Demo.draftsRoot }
        #endif
        return Drafts.defaultRoot.appending(path: "users/\(login)")
    }

    /// Returns the unsent conversation comment on a pull request or an issue. Every page that shows the item
    /// uses the same instance, so the user can't send a comment twice if the page moves to another part of the screen
    /// during the request.
    /// - Parameter subjectID: The node ID of the pull request or issue.
    func commentDraft(on key: ItemKey, subjectID: String) -> CommentDraft {
        if let draft = commentDrafts[key] { return draft }
        let draft = CommentDraft(key: key, subjectID: subjectID, store: github, root: draftsRoot)
        draft.load()
        commentDrafts[key] = draft
        return draft
    }

    /// Creates the changed files of `pullRequest`. They mark a comment as new when somebody else
    /// added it after the user's last visit, and they save the review's pending comments in this
    /// user's directory.
    private func changedFiles(of pullRequest: PullRequest) -> ChangedFiles {
        let files = ChangedFiles(
            pullRequest: pullRequest, store: github, lastVisit: lastFilesVisit(of: pullRequest), archives: archives,
            draftsRoot: draftsRoot
        )
        // A review changes the pull request's review decision, and the lists show it.
        files.onReviewSubmitted { [github, key = pullRequest.key] in Task { await github.refetch(key) } }
        #if DEBUG
        if Demo.isOn {
            files.inventedDiff = Demo.shownDiff
            files.inventedDrafts = Demo.drafts
            if Demo.showsFiles, !["files", "downloading", "jump"].contains(Demo.screen) { files.inventedFile = Demo.file }
            files.inventedProgress = Demo.archiveProgress
            if Demo.screen != "definition-partial", Demo.archiveProgress == nil { files.inventedFiles = Demo.repositoryFiles }
            if Demo.showsDefinition { files.inventedLookup = (Demo.identifier, Demo.screen == "references") }
            files.inventedView = Demo.screen == "file" ? .wholeFile : Demo.screen == "rendered" ? .rendered : nil
            // The pull request's page shows the number of pending comments, and the invented comments are added only
            // after the diff loads. A screen that shows the files loads the diff itself.
            if !Demo.showsFiles { Task { await files.run() } }
        }
        #endif
        return files
    }

    /// When the user last visited each pull request's files, by the pull request's ID.
    private var filesVisits: [String: Date] { defaults.dictionary(forKey: visitsKey) as? [String: Date] ?? [:] }

    /// Shows the changed files of `pullRequest` in `tab`. The diff scrolls to `target`, or to the row
    /// that was last at the top when `target` is nil. The files are the `ChangedFiles` that the tab
    /// created when it opened the pull request.
    func showFiles(of pullRequest: PullRequest, in tab: AppTab, at target: DeepLink.PullRequestTarget? = nil) {
        let shown = sharedFiles(of: pullRequest)
        shown.closePages()
        if let target { shown.show(target) }
        // The files were created when the tab opened the pull request, and the user may have visited them since.
        shown.lastVisit = lastFilesVisit(of: pullRequest)
        openFiles[tab] = shown
        files[tab] = shown
    }

    /// Saves the current time as the user's last visit to the files that `tab` shows. Skips
    /// a pull request that is merged or closed, because `forgetClosedVisits()` would delete its visit.
    func saveFilesVisit(in tab: AppTab) {
        guard let pullRequest = files[tab].flatMap({ github.pullRequest($0.pullRequest) }), pullRequest.state == .open else { return }
        var visits = filesVisits
        visits[pullRequest.id] = .now
        defaults.set(visits, forKey: visitsKey)
    }

    /// Watches the store and deletes the saved visit to each pull request that is merged or closed.
    /// Runs until its task is cancelled.
    func forgetClosedVisits() async {
        let closed = Observations { @MainActor [github] in Set(github.heldPullRequests.filter { $0.state != .open }.map(\.id)) }
        for await ids in closed {
            let visits = filesVisits
            let kept = visits.filter { !ids.contains($0.key) }
            if kept.count != visits.count { defaults.set(kept, forKey: visitsKey) }
        }
    }

    /// Loads the user's organizations for the owner picker, unless they're already loaded. If
    /// the load fails, the account menu omits the picker, and the next call tries again.
    func loadOwners() async {
        // GitHub rejects the demo users' tokens.
        guard viewer == nil, !isLoadingOwners, !Demo.isOn else { return }
        isLoadingOwners = true
        defer { isLoadingOwners = false }
        do {
            let viewer = try await client.viewer()
            self.viewer = viewer
            // The user may have left the saved organization, so fall back to the user's own login.
            // Otherwise use GitHub's capitalization of the login, because the picker and the store
            // compare logins case-sensitively.
            owner = viewer.account(owner)?.login ?? login
        } catch {
            log.error("couldn't load the organizations of \(self.login, privacy: .public): \(error, privacy: .public)")
        }
    }

    /// Returns the pull requests that the store reloads by ID on each refresh of `owner`, most
    /// important first: the pull requests that the tabs have open, then every row of the attention
    /// list. The rows include the stack members that don't need the user's attention.
    private func watched(in owner: String) -> [ItemKey] {
        guard owner == self.owner else { return [] }
        let rows = InboxFilter.needsAttention.list(
            pullRequests, repositories: repositories, viewer: login, attention: github.attention(of: owner), now: .now,
            showingAllBots: false
        )
        return Array(open.values) + rows.pullRequests.map(\.key)
    }
}
#endif
