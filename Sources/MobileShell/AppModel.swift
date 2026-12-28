#if os(iOS)
import AccountsUI
import Foundation
import GitHubKit
import os
import StateKit

private let log = Logger(subsystem: "com.coderinserepeat.hermes", category: "store")

/// The iOS app's state that outlives a view: who is signed in, and the current user's GitHub
/// state. It is the iOS counterpart of the Mac's `AppStore`.
@Observable @MainActor
final class AppModel {
    let accounts: AccountsModel
    /// The current user's state. Nil while nobody is signed in.
    private(set) var user: UserModel?

    init() {
        #if DEBUG
        accounts = Demo.accounts()
        #else
        accounts = AccountsModel()
        #endif
        userChanged()
    }

    /// Makes `user` the accounts model's current user. Call it when that user changes. Each
    /// user gets a new `UserModel`, so one user's lists never show for another user.
    func userChanged() {
        guard accounts.currentLogin != user?.login else { return }
        if let login = accounts.currentLogin, let client = accounts.client {
            let user = UserModel(login: login, client: client)
            self.user = user
            Task { await user.loadOwners() }
        } else {
            user = nil
        }
    }

    /// Saves the current user's store for the next launch. Call it when the app goes to the
    /// background, which is the last moment an iOS app is sure to run.
    func saveSnapshot() {
        guard !Demo.isOn, let snapshot = user?.github.snapshot() else { return }
        // The write is atomic, so the last snapshot stays if iOS suspends the app before the write ends.
        Task.detached(priority: .utility) {
            do {
                try snapshot.write(to: StoreSnapshot.url)
            } catch {
                log.error("snapshot not saved: \(error, privacy: .public)")
            }
        }
    }
}

/// One signed-in user's state: their GitHub store, the owners they can pick, the owner whose
/// lists show, and the pull request that each tab has open.
@Observable @MainActor
final class UserModel {
    let login: String
    /// Everything the app has loaded from GitHub as this user.
    let github: GitHubStore
    /// The user's profile with their organizations. Nil until it loads.
    private(set) var viewer: ViewerProfile?
    /// The login of the owner whose lists show: the user, or one of the user's organizations.
    /// It is saved for the next launch. Picking another owner closes the open pull requests.
    var owner: String {
        didSet {
            guard owner != oldValue else { return }
            defaults.set(owner, forKey: ownerKey)
            open = [:]
        }
    }
    /// The pull request that each tab has open.
    var open: [AppTab: ItemKey] = [:]

    private let client: GitHubClient
    private let defaults: UserDefaults
    private var ownerKey: String { "selectedOwner.\(login)" }

    /// The owners the user can pick: the user, then their organizations. Empty until the
    /// user's profile loads.
    var owners: [Account] { viewer?.accounts ?? [] }

    /// - Parameters:
    ///   - client: Sends requests as `login`.
    ///   - defaults: Stores the selected owner.
    init(login: String, client: GitHubClient, defaults: UserDefaults = .standard) {
        self.login = login
        self.client = client
        self.defaults = defaults
        github = GitHubStore(client: client)
        owner = defaults.string(forKey: "selectedOwner.\(login)") ?? login

        // Another user's snapshot is dropped by `signedIn(as:)`.
        if !Demo.isOn { github.restore(from: StoreSnapshot.url) }
        github.signedIn(as: login)
        github.watched = { [weak self] owner in self?.watched(in: owner) ?? [] }

        #if DEBUG
        if Demo.isOn { Demo.fill(github, viewer: login) }
        if ProcessInfo.processInfo.environment["HERMES_SCREEN"] == "pull-request" {
            open[.inbox] = github.lists(of: owner).openPullRequests.first
        }
        #endif
    }

    /// Loads the user's organizations for the owner picker, unless they have loaded. A failed
    /// load leaves the picker out, and the next call tries again.
    func loadOwners() async {
        // GitHub rejects the demo users' tokens.
        guard viewer == nil, !Demo.isOn else { return }
        do {
            let viewer = try await client.viewer()
            self.viewer = viewer
            // The user may have left the saved organization.
            if viewer.account(owner) == nil { owner = login }
        } catch {
            log.error("couldn't load the organizations of \(self.login, privacy: .public): \(error, privacy: .public)")
        }
    }

    /// The pull requests that the lists show, most important first: the open ones, then the
    /// attention inbox. Each refresh of `owner` loads them again by ID.
    private func watched(in owner: String) -> [ItemKey] {
        guard owner == self.owner else { return [] }
        let attention = github.attention(of: owner)
        let now = Date.now
        let needingViewer = github.openPullRequests(of: owner).filter {
            InboxFilter.needsAttention.matches($0, viewer: login, attention: attention, now: now, showingAllBots: false)
        }
        return Array(open.values)
            + attentionList(needingViewer, viewer: login, signals: attention, now: now).map(\.pullRequest.key)
    }
}
#endif
