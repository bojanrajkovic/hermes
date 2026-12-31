import AppKit
import Foundation
import GitHubKit
import HermesUI
import RepoKit
import SessionsUI
import StateKit

/// What every window shares: the signed-in user, the GitHub store, Claude
/// sessions, and settings. Each window has its own `WindowModel` on top.
@Observable
@MainActor
final class AppStore {
    enum Startup: Equatable {
        case loading
        case failed(StartupProblem)
        case ready(ViewerProfile)
    }

    let client: GitHubClient
    /// Everything Hermes knows about GitHub, for every account.
    let github: GitHubStore
    let repoCache: RepoCache
    let sessions: SessionStore
    let localStacks: LocalStacks
    private let defaults: UserDefaults

    private(set) var startup: Startup = .loading
    /// The window that was key last. Links open there.
    @ObservationIgnored weak var frontmost: WindowModel?
    /// Every window that is up.
    @ObservationIgnored let windows = NSHashTable<WindowModel>.weakObjects()
    /// Opens a window. Set by the menu commands, since only a view or a command can open one.
    /// Setting it opens the links in `waitingLinks`.
    @ObservationIgnored var openWindow: ((WindowState) -> Void)? {
        didSet {
            let links = waitingLinks
            waitingLinks = []
            for url in links { open(url) }
        }
    }
    /// Links that arrived before `openWindow` was set.
    @ObservationIgnored private var waitingLinks: [URL] = []
    /// The last link Hermes sent to the browser, and when.
    @ObservationIgnored private var lastHandoff: (url: URL, date: Date)?

    var viewer: ViewerProfile? {
        if case .ready(let viewer) = startup { viewer } else { nil }
    }

    /// The account a new window shows: the one picked last in any window.
    var lastLogin: String? {
        get { defaults.string(forKey: Keys.account) }
        set { defaults.set(newValue, forKey: Keys.account) }
    }

    /// False until the user finishes first-run setup. Everyone sees it once, existing users included.
    var hasFinishedSetup: Bool {
        didSet { defaults.set(hasFinishedSetup, forKey: Keys.finishedSetup) }
    }

    /// Repositories left out of every list, the sidebar, and ⌘K. Their pull requests still open from a link.
    var ignoredRepositories: Set<RepositoryRef> {
        get { ignoreList.repositories }
        set { ignoreList.repositories = newValue }
    }

    /// The ignore list in force: empty when the app was launched with `HERMES_SHOW_IGNORED=1`.
    var ignored: Set<RepositoryRef> { ignoreList.inForce }

    private let ignoreList: IgnoreList

    /// Every repository Hermes has loaded in any account, for the ignore list's picker.
    var knownRepositories: [RepositoryRef] { github.knownRepositories }

    /// A `hermes://` link to what the window used last showed. The first window of a launch opens
    /// there when macOS does not restore windows.
    var lastPlace: URL? {
        get { defaults.url(forKey: Keys.lastPlace) }
        set { defaults.set(newValue, forKey: Keys.lastPlace) }
    }

    var showingAllBots: Bool {
        didSet { defaults.set(showingAllBots, forKey: Keys.showingAllBots) }
    }
    /// The bundle ID of the app that opens web pages, or nil for the system's default browser.
    /// Users whose default browser is a link router set this to a real browser.
    var webBrowser: String? {
        didSet { defaults.set(webBrowser, forKey: Keys.webBrowser) }
    }
    /// Seconds between automatic reloads of the lists.
    var refreshInterval: TimeInterval {
        didSet {
            defaults.set(refreshInterval, forKey: Keys.refreshInterval)
            github.backgroundInterval = refreshInterval
        }
    }

    /// Whether Hermes runs webhook forwarders. Off until the user asks: each one creates a
    /// webhook on a repository.
    var usesWebhooks: Bool {
        didSet {
            defaults.set(usesWebhooks, forKey: Keys.usesWebhooks)
            Task {
                await checkOrganizationHookScope()
                await syncForwarders()
            }
        }
    }
    let forwarders = Forwarders()
    /// The relay tenants this Mac uses.
    let relays: Relays
    let notifier: Notifier
    /// Whether the `gh` token may create an organization's webhook, or nil until the first
    /// check answers. Checked when Hermes comes to the front, which is when a `gh auth refresh`
    /// in a terminal has just finished.
    private(set) var hasOrganizationHookScope: Bool?

    /// The organizations the viewer owns. Each can have one forwarder for all its repositories.
    var ownedOrganizations: [String] {
        (viewer?.organizations ?? []).filter(\.canAdminister).map(\.login)
    }

    /// The owned organizations the user picked to forward. None until they pick: the webhook
    /// is one every owner of the organization sees.
    var forwardedOrganizations: Set<String> {
        didSet {
            defaults.set(forwardedOrganizations.sorted(), forKey: Keys.forwardedOrganizations)
            Task {
                await checkOrganizationHookScope()
                await syncForwarders()
            }
        }
    }

    func checkOrganizationHookScope() async {
        guard usesWebhooks else { return }
        hasOrganizationHookScope = await GitHubAuth.scopes().contains(WebhookForwarder.organizationScope)
    }

    private enum Keys {
        static let usesWebhooks = "usesWebhooks"
        static let forwardedOrganizations = "forwardedOrganizations"
        static let account = "selectedAccount"
        static let showingAllBots = "showingAllBots"
        static let refreshInterval = "refreshInterval"
        static let finishedSetup = "finishedSetup"
        static let lastPlace = "lastPlace"
        static let webBrowser = "webBrowser"
    }

    /// - Parameters:
    ///   - cloud: The store that syncs the ignore list. Tests and snapshots pass nil, which saves the list only in `defaults`.
    ///   - canNotify: Whether Hermes can post notifications. True only when it runs from its app bundle.
    init(
        client: GitHubClient = GitHubClient(), repoCache: RepoCache = RepoCache(),
        sessions: SessionStore = SessionStore(), defaults: UserDefaults = .standard, cloud: (any CloudStore)? = nil,
        canNotify: Bool = false
    ) {
        self.client = client
        github = GitHubStore(client: client)
        self.repoCache = repoCache
        self.sessions = sessions
        localStacks = LocalStacks(sessions: sessions)
        self.defaults = defaults
        // This closure calls `WebBrowser.open` directly, so relay pages don't set `lastHandoff`. Relay pages
        // link back to Hermes with hermes:// URLs, and a router that sends one back is caught on its second trip.
        relays = Relays(defaults: defaults) { [defaults] url in
            WebBrowser.open(url, in: defaults.string(forKey: Keys.webBrowser))
        }
        showingAllBots = defaults.bool(forKey: Keys.showingAllBots)
        webBrowser = defaults.string(forKey: Keys.webBrowser)
        hasFinishedSetup = defaults.bool(forKey: Keys.finishedSetup)
        ignoreList = IgnoreList(defaults: defaults, cloud: cloud)
        notifier = Notifier(relays: relays, github: github, ignoreList: ignoreList, defaults: defaults, canPost: canNotify)
        usesWebhooks = defaults.bool(forKey: Keys.usesWebhooks)
        forwardedOrganizations = Set(defaults.stringArray(forKey: Keys.forwardedOrganizations) ?? [])
        let interval = defaults.double(forKey: Keys.refreshInterval)
        refreshInterval = interval > 0 ? interval : 60
        github.backgroundInterval = refreshInterval
        github.isActive = { NSApp?.isActive ?? true }
        github.watched = { [weak self] login in self?.watched(in: login) ?? [] }
        relays.currentLogin = { [weak self] in self?.viewer?.login }
        relays.onEvent = { [weak self] event in
            self?.updates.apply(event)
            self?.notifier.received(event)
        }
        relays.onRepositoriesChanged = { [weak self] owners in
            for owner in owners { self?.github.markRepositoriesStale(owner) }
        }
    }

    /// Loads the signed-in user once. Windows that open later reuse it.
    func start() async {
        startup = .loading
        do {
            let viewer = try await client.viewer()
            github.signedIn(as: viewer.login)
            startup = .ready(viewer)
            for account in viewer.accounts {
                Task { _ = await AvatarCache.shared.image(for: account.avatarURL) }
            }
        } catch {
            startup = .failed(StartupProblem(error))
        }
    }

    /// Keeps the webhook forwarders in step with the settings and the windows, until its task
    /// is cancelled. The store polls GitHub itself while windows show its accounts.
    func keepForwardersInSync() async {
        while (try? await Task.sleep(for: GitHubStore.tick)) != nil { await syncForwarders() }
    }

    /// Runs a forwarder for each organization the user picked and each of the viewer's own
    /// repositories that a window watches, or none when the setting is off. A repository a
    /// relay covers gets none.
    func syncForwarders() async {
        relays.sync()
        guard usesWebhooks, let viewer = viewer?.login else { return forwarders.stopAll() }
        let logins = Set(windows.allObjects.compactMap { $0.account?.login })
        let wanted = Forwarders.targets(
            watched: logins.sorted().flatMap { watched(in: $0) }.map(\.repository), viewer: viewer,
            organizations: hasOrganizationHookScope == true ? forwardedOrganizations.intersection(ownedOrganizations) : [],
            waiting: forwarders.waiting, covered: relays.covered
        )
        await forwarders.sync(to: wanted) { [weak self] event in self?.updates.apply(event) }
    }

    @ObservationIgnored private lazy var updates = WebhookUpdates(store: github) { [weak self] login in
        self?.windows.allObjects.contains { $0.account?.login == login } == true
    }

    /// Opens a link in the frontmost window, or in a new window when it ends in `?window=new`
    /// or no window is up. Web links that Hermes doesn't open itself go to the browser. For a
    /// link it can't open, Hermes shows an error in the frontmost window.
    func open(_ url: URL) {
        let link: DeepLink
        switch LinkRoute(url: url, handoff: lastHandoff, now: .now) {
        case .relay(let relayLink): return open(relayLink)
        case .browser: return openInBrowser(url)
        case .refused(let message):
            frontmost?.resolveError = message
            return
        case .place(let place): link = place
        }
        let asksForWindow = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .contains { $0.name == "window" && $0.value == "new" } == true
        if let frontmost, !asksForWindow {
            Task { await frontmost.open(link) }
        } else if let openWindow {
            openWindow(WindowState(url: url))
        } else {
            waitingLinks.append(url)
        }
    }

    /// Opens a web page in the browser picked in Settings. It also records the link and the
    /// time, so `LinkRoute` can tell when a link router sends the link straight back.
    func openInBrowser(_ url: URL) {
        lastHandoff = (url, .now)
        WebBrowser.open(url, in: webBrowser)
    }

    /// Takes one step of setting up or joining a relay tenant. A link that fails is reported
    /// in the frontmost window.
    private func open(_ link: RelayLink) {
        switch link {
        case .setup(let code, let state):
            // GitHub sends back the state Hermes gave it. Any other link was not asked for.
            guard relays.setup?.state == state else {
                frontmost?.resolveError = "This relay setup link does not belong to a setup Hermes started."
                return
            }
            Task { await relays.finishSetup(code: code) }
        case .session(let tenantID, let grant, let state):
            Task {
                if let error = await relays.finishSignIn(tenantID: tenantID, grant: grant, state: state) {
                    frontmost?.resolveError = error
                }
                await syncForwarders()
            }
        case .join(let tenant):
            if let refusal = relays.refusal(of: tenant) {
                frontmost?.resolveError = refusal
                return
            }
            let host = tenant.server.host() ?? tenant.server.absoluteString
            guard offersRelay(tenant, question: "Join the relay at \(host)?", accept: "Join", decline: "Cancel") else { return }
            relays.join(tenant)
            // The tenant's owner may have published it since the launch read the accounts' files.
            Task { await loadPublishedRelays() }
        }
    }

    /// Asks whether to use a relay tenant. A link or a published file can come from someone
    /// else, so the user sees the server before anything is sent to it.
    private func offersRelay(_ tenant: RelayTenant, question: String, accept: String, decline: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = "The relay is at \(tenant.server.host() ?? tenant.server.absoluteString). Hermes opens your browser to sign in with GitHub. GitHub shows which account owns the relay's App. Cancel there if it is not the account you expect. The relay then sends this Mac the changes in the repositories you can see, as they happen."
        alert.addButton(withTitle: accept)
        alert.addButton(withTitle: decline)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Waits until a relay can send reasons and the user has finished first-run setup, and then asks whether the user
    /// wants notifications. It waits for setup because the wizard has the same switch. Returns after the user answers.
    func askAboutNotifications() async {
        let isReady = Observations { self.notifier.isAsking && self.hasFinishedSetup && self.viewer != nil }
        for await isReady in isReady where isReady {
            let alert = NSAlert()
            alert.messageText = "Get notifications through this relay?"
            alert.informativeText = "Hermes can notify you about review requests, comments, failed checks, and more. To choose which ones, open Notifications in Settings."
            alert.addButton(withTitle: "Get Notifications")
            alert.addButton(withTitle: "Not Now")
            return notifier.turn(on: alert.runModal() == .alertFirstButtonReturn)
        }
    }

    /// Looks, once a launch, for a relay tenant that each of the viewer's accounts publishes
    /// in its `.github-private` repository, and asks about the ones this Mac does not use. A tenant
    /// the user turns down is not asked about again. Settings lists it, with a Connect button.
    func discoverRelays() async {
        guard !hasLookedForRelays, viewer != nil else { return }
        hasLookedForRelays = true

        for published in await loadPublishedRelays() where relays.shouldOffer(published.tenant) {
            let name = account(published.account)?.name ?? published.account
            if offersRelay(published.tenant, question: "\(name) has a relay. Connect?", accept: "Connect", decline: "Not Now") {
                relays.join(published.tenant, organization: published.organization)
            } else {
                relays.decline(published.tenant)
            }
        }
    }

    /// Reads the relay tenant each of the viewer's accounts publishes, and records them. The
    /// launch reads them, and so does joining a tenant by a link, which names no account.
    @discardableResult
    private func loadPublishedRelays() async -> [PublishedRelay] {
        let published = await client.publishedRelays(of: viewer?.accounts ?? [])
        relays.found(published)
        return published
    }

    @ObservationIgnored private var hasLookedForRelays = false

    /// The account with this login, when the viewer has it.
    func account(_ login: String?) -> Account? { viewer?.account(login) }

    /// The pull requests an account's windows show, most important first: the open ones,
    /// those with a session, the attention inbox, then the lists on screen.
    private func watched(in login: String) -> [ItemKey] {
        let windows = windows.allObjects.filter { $0.account?.login == login }
        guard let window = windows.first else { return [] }
        return windows.compactMap(\.openPullRequest)
            + sessions.sessions.compactMap { window.linkedPullRequest(of: $0)?.key }
            + window.attentionItems.map(\.pullRequest.key)
            + windows.flatMap(\.listedPullRequests).map(\.key)
    }
}
