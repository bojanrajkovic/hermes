#if os(iOS)
import AccountsUI
import DiffUI
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

enum AppTab: Hashable {
    case inbox, repositories, search
}

/// The app for one signed-in user. It shows the tabs and the pull request or issue that a tab
/// has open.
///
/// On a narrow screen, a tab pushes its open item onto its own navigation stack. On a
/// wide screen, such as an unfolded phone or an iPad, the tabs are in a pane
/// `Theme.listPaneWidth` wide, with the tab bar under the list, and the open item
/// fills the rest of the screen.
struct MainView: View {
    private let accounts: AccountsModel
    @Bindable private var user: UserModel
    /// A link that the view hasn't followed yet. It comes from another app, or from a tap in
    /// Hermes before the lists loaded.
    @Binding private var link: URL?
    @State private var tab: AppTab
    /// The navigation path of the Repositories tab. It is empty while the tab shows its list of
    /// repositories, and otherwise contains the repository whose pull requests the tab shows.
    @State private var repositoryPath: [RepositoryRef] = []
    /// Why a link couldn't open.
    @State private var linkError: String?
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var store: GitHubStore { user.github }

    init(accounts: AccountsModel, user: UserModel, link: Binding<URL?>) {
        self.accounts = accounts
        self.user = user
        _link = link
        var tab = AppTab.inbox
        #if DEBUG
        if ProcessInfo.processInfo.environment["HERMES_SCREEN"] == "repositories" { tab = .repositories }
        if ["issues", "issue"].contains(Demo.screen) {
            tab = .repositories
            _repositoryPath = State(initialValue: [RepositoryRef(owner: user.owner, name: "hermes")])
        }
        if Demo.screen == "search" { tab = .search }
        #endif
        _tab = State(initialValue: tab)
    }

    var body: some View {
        let isWide = sizeClass == .regular
        HStack(spacing: 0) {
            tabs
                .frame(maxWidth: isWide ? Theme.listPaneWidth : .infinity)
                // The pane is narrow on any screen, and a compact tab view puts its tab bar at the bottom.
                .environment(\.horizontalSizeClass, .compact)
                .environment(\.isListPane, isWide)
                .refreshing(user.owner, in: store)
                // A change of owner creates the tabs again, so the Inbox's filter and each tab's navigation stack reset.
                .id(user.owner)
            if isWide {
                Divider().ignoresSafeArea()
                withFiles(of: tab) {
                    NavigationStack {
                        if let files = user.files[tab] {
                            // The pull request's page moves to the list pane while its files show here.
                            FilesChangedPage(files: files, store: store)
                        } else if let key = user.open[tab] {
                            ItemPage(key: key, store: store)
                        } else {
                            ContentUnavailableView("No Pull Request Selected", systemImage: "arrow.triangle.pull")
                        }
                    }
                }
                // When the open item changes, the stack resets to the new item's page.
                .id(user.open[tab])
            }
        }
        // The diff loads here, and not in a page, because a page's task stops when another page covers it.
        .task(id: user.files[tab].map(ObjectIdentifier.init)) { await user.files[tab]?.run() }
        // Saves the visit once the files have loaded, so the new comments stay marked after a failed load.
        .onChange(of: user.files[tab]?.hasLoaded) { _, hasLoaded in
            if hasLoaded == true { user.saveFilesVisit(in: tab) }
        }
        .task { await user.forgetClosedVisits() }
        .environment(\.isDemo, Demo.isOn)
        // A link in a comment opens in the app when the app has a page for the link's target.
        .environment(\.openURL, OpenURLAction { url in
            follow(url)
            return .handled
        })
        .onChange(of: link, initial: true) { followIncomingLink() }
        // Observes `lastRefresh` because `hasLoaded` becomes true before the repositories load.
        .onChange(of: store.lists(of: user.owner).lastRefresh) { followIncomingLink() }
        // A change of owner rebuilds the tabs. The Repositories tab's path is stored outside the
        // tabs, so `onChange` empties it.
        .onChange(of: user.owner) { repositoryPath = [] }
        .alert("Couldn't Open the Link", isPresented: Binding { linkError != nil } set: { if !$0 { linkError = nil } }) {
            Button("OK") {}
        } message: {
            Text(linkError ?? "")
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Inbox", systemImage: "tray", value: .inbox) {
                withFiles(of: .inbox) {
                    NavigationStack {
                        InboxView(store: store, owner: user.owner, viewer: user.login, open: $user.open[.inbox])
                            .toolbar {
                                ToolbarItem(placement: .topBarTrailing) {
                                    AccountMenu(model: accounts, owners: user.owners, owner: $user.owner)
                                }
                            }
                    }
                }
            }
            Tab("Repositories", systemImage: "book.closed", value: .repositories) {
                withFiles(of: .repositories) {
                    // The path is a binding so that a link can push a repository's list too.
                    NavigationStack(path: $repositoryPath) {
                        RepositoriesView(store: store, login: user.owner, open: $user.open[.repositories])
                            // The user can go back to this list while a pull request is open beside
                            // the pane. While a repository's list covers this list, the repository's list pushes the page.
                            .modifier(PushesPullRequestInListPane(store: store, isOnTop: repositoryPath.isEmpty))
                    }
                }
            }
            Tab("Search", systemImage: "magnifyingglass", value: .search) {
                withFiles(of: .search) {
                    NavigationStack {
                        SearchView(store: store, owner: user.owner, open: $user.open[.search])
                    }
                }
            }
        }
    }

    /// Sets the `tabFiles` environment value of `content` to the changed files of `tab`. Every
    /// page reads the files from the environment, so only this function refers to `UserModel`.
    private func withFiles(of tab: AppTab, @ViewBuilder _ content: () -> some View) -> some View {
        content().environment(\.tabFiles, TabFiles(user: user, tab: tab))
    }

    // MARK: Links

    /// Follows the link that another app opened, then clears it.
    private func followIncomingLink() {
        guard let url = link else { return }
        link = nil
        follow(url)
    }

    /// Opens the target of `url` in the app, on the tab and page that show it, or in the browser
    /// when the app can't show it.
    private func follow(_ url: URL) {
        let lists = store.lists(of: user.owner)
        switch LinkRoute(url: url, open: user.open[tab], repositories: lists.repositories, hasLoadedLists: lists.lastRefresh != nil) {
        case .item(let key):
            if store.pullRequest(key) == nil, store.issue(key) == nil { Task { await resolve(key) } } else { show(key) }
        case .repository(let repository):
            tab = .repositories
            // Closes the item that the tab had open, so the repository's list shows.
            user.open[.repositories] = nil
            repositoryPath = [repository]
        case .waitForLists:
            link = url
        case .stack(let repository, let number):
            Task { await showStack(number, in: repository) }
        case .browser(let page):
            // Opens the route's page instead of `url`, because iOS would send a `hermes://` link back to the app.
            UIApplication.shared.open(page)
        case .unreadable:
            linkError = "Hermes can't open \(url.absoluteString)."
        }
    }

    /// Opens the page of a pull request or an issue in the current tab, or in the Inbox when the
    /// current tab can't push a page.
    private func show(_ key: ItemKey) {
        // The Repositories tab starts on its list of repositories, which doesn't push a page on a narrow screen.
        if tab == .repositories && repositoryPath.isEmpty && sizeClass != .regular { tab = .inbox }
        user.open[tab] = key
    }

    /// Fetches the item for `key` from GitHub, and opens its page.
    private func resolve(_ key: ItemKey) async {
        do {
            let item = try await store.client.item(key)
            switch item {
            case .pullRequest(let pullRequest):
                // Stores the pull request under the key that GitHub returned, because a link can write
                // the repository's name in a different letter case.
                store.store(item, for: pullRequest.key)
                show(pullRequest.key)
            case .issue:
                store.store(item, for: key)
                show(key)
            }
        } catch {
            linkError = "Couldn't load \(key): \(describe(error))"
        }
    }

    /// Opens the page of a stack's bottom pull request, then opens the stack's page on top of it.
    private func showStack(_ number: Int, in repository: RepositoryRef) async {
        do {
            guard let bottom = try await store.client.stackPullRequests(repository: repository, number: number).first else {
                linkError = "Stack \(number) in \(repository) has no pull requests."
                return
            }
            // A stack's bottom pull request is often merged, so the store may not have it.
            let key = ItemKey(repository: repository, number: bottom)
            if store.pullRequest(key) == nil { await resolve(key) } else { show(key) }

            // Continues only if the bottom pull request opened, because `resolve` can fail. Compares numbers
            // instead of keys, because `resolve` can open a key in a different letter case.
            guard let opened = user.open[tab], opened.number == bottom, store.pullRequest(opened)?.stack?.stackNumber == number
            else { return }
            user.files[tab] = nil
            user.linkedStack = opened
        } catch {
            linkError = "Couldn't open stack \(number) in \(repository): \(describe(error))"
        }
    }
}

extension View {
    /// Pushes the tab's open pull request or issue above this list, except in the list pane,
    /// where the item shows beside the pane.
    ///
    /// The list itself declares the destination, so the tab's navigation stack pushes the item
    /// above the list at any depth.
    func pushing(_ open: Binding<ItemKey?>, in store: GitHubStore) -> some View {
        modifier(PushesOpenPullRequest(open: open, store: store))
    }
}

private struct PushesOpenPullRequest: ViewModifier {
    @Binding var open: ItemKey?
    let store: GitHubStore
    @Environment(\.isListPane) private var isListPane

    func body(content: Content) -> some View {
        content
            .navigationDestination(item: isListPane ? .constant(nil) : $open) { key in
                // When the open item changes, the page drops the page that a row pushed.
                ItemPage(key: key, store: store).id(key)
            }
            .modifier(PushesPullRequestInListPane(store: store))
    }
}

/// In the list pane, pushes the page of the tab's open pull request above this view, while the
/// pull request's files show beside the pane. Going back from the page closes the files, and
/// the page shows beside the pane again.
private struct PushesPullRequestInListPane: ViewModifier {
    let store: GitHubStore
    /// False while another page of the tab's stack covers this view. That page pushes the pull request's page.
    var isOnTop = true
    @Environment(\.isListPane) private var isListPane
    @Environment(\.tabFiles) private var files

    func body(content: Content) -> some View {
        let pushesPage = isListPane && isOnTop
        let isPagePushed = Binding {
            pushesPage && files?.shown != nil
        } set: { isPushed in
            if !isPushed, pushesPage { files?.close() }
        }
        content.navigationDestination(isPresented: isPagePushed) {
            if let shown = files?.shown { PullRequestPage(key: shown.pullRequest, store: store) }
        }
    }
}

extension EnvironmentValues {
    /// True in the list pane beside the open item, where rows have less room.
    @Entry var isListPane = false
}

extension View {
    /// Polls GitHub for the account's lists while this view is on screen, and reloads them when
    /// the user pulls a list down.
    fileprivate func refreshing(_ login: String, in store: GitHubStore) -> some View {
        modifier(Refreshing(login: login, store: store))
    }
}

private struct Refreshing: ViewModifier {
    let login: String
    let store: GitHubStore
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        // Demo mode skips the polling and the reloads, because GitHub rejects the demo users' tokens.
        if Demo.isOn {
            content
        } else {
            content
                // The reload runs in its own task, so it finishes even if SwiftUI cancels the `refreshable` task.
                .refreshable { await Task { await store.refresh(login, everything: true) }.value }
                .showing(.account(login), in: store)
                .onChange(of: phase) {
                    if phase == .active { Task { await store.refreshIfStale(login) } }
                }
        }
    }
}
#endif
