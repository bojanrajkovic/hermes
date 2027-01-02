#if os(iOS)
import AccountsUI
import DiffUI
import GitHubKit
import HermesUI
import MarkdownUI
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
/// fills the rest of the screen. `ListPane` decides when the pane is hidden.
struct MainView: View {
    private let accounts: AccountsModel
    @Bindable private var user: UserModel
    private let relays: RelaysModel
    private let push: PushModel
    /// A link that the view hasn't followed yet. It comes from another app, or from a tap in
    /// Hermes before the lists loaded.
    @Binding private var link: URL?
    @State private var tab: AppTab
    /// The navigation path of the Repositories tab. It is empty while the tab shows its list of
    /// repositories, and otherwise contains the repository whose pull requests the tab shows.
    @State private var repositoryPath: [RepositoryRef] = []
    /// Why a link couldn't open.
    @State private var linkError: String?
    /// Whether the sheet that manages the ignored repositories is on screen.
    @State private var isIgnoreListShown = false
    /// Whether the sheet that lists the relays is on screen.
    @State private var isRelaysShown = Demo.screen == "relays"
    /// Whether the sheet with the notification switches is on screen.
    @State private var isNotificationsShown = Demo.showsNotifications
    /// Whether the window is taller than it is wide.
    @State private var isPortrait = false
    /// The `userHidIt` value for `ListPane.isHidden`. Selecting a tab sets it to false.
    @State private var userHidListPane: Bool?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var store: GitHubStore { user.github }
    private var slide: Animation { .interpolatingSpring(Theme.pushSpring) }

    init(accounts: AccountsModel, user: UserModel, relays: RelaysModel, push: PushModel, link: Binding<URL?>) {
        self.accounts = accounts
        self.user = user
        self.relays = relays
        self.push = push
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
        let isPaneHidden = isWide
            && ListPane.isHidden(isPortrait: isPortrait, hasOpenItem: user.open[tab] != nil, userHidIt: userHidListPane)
        HStack(spacing: 0) {
            tabs
                .frame(minWidth: isWide ? Theme.listPaneWidth : nil, maxWidth: isWide ? Theme.listPaneWidth : .infinity)
                // The hidden pane keeps its width and moves past the leading edge of the window. It stays in the
                // view hierarchy, so the tabs keep their navigation stacks and scroll positions.
                .frame(width: isPaneHidden ? 0 : nil, alignment: .trailing)
                .opacity(isPaneHidden ? 0 : 1)
                .animation(reduceMotion ? nil : slide, value: isPaneHidden)
                .accessibilityHidden(isPaneHidden)
                // The pane is narrow on any screen, and a compact tab view puts its tab bar at the bottom.
                .environment(\.horizontalSizeClass, .compact)
                .environment(\.isListPane, isWide)
                .refreshing(user.owner, in: store)
                // A change of owner creates the tabs again, so the Inbox's filter and each tab's navigation stack reset.
                .id(user.owner)
            if isWide {
                HStack(spacing: 0) {
                    if !isPaneHidden { Divider().ignoresSafeArea() }
                    detail(isPaneHidden: isPaneHidden)
                        // Each tab has its own pages, so selecting another tab creates this view again.
                        .id(tab)
                }
                // The page changes to its new width at once and then slides into place. Animating the width
                // would make SwiftUI measure every row of the diff again on each frame.
                .keyframeAnimator(initialValue: 0, trigger: isPaneHidden) { page, offset in
                    page.offset(x: offset)
                } keyframes: { _ in
                    MoveKeyframe(reduceMotion ? 0 : isPaneHidden ? Theme.listPaneWidth : -Theme.listPaneWidth)
                    SpringKeyframe(0, spring: Theme.pushSpring)
                }
            }
        }
        .background {
            // Ignores the safe area, because the keyboard would otherwise make a portrait window measure as landscape.
            Color.clear
                .onGeometryChange(for: Bool.self) { $0.size.height > $0.size.width } action: { isPortrait = $0 }
                .ignoresSafeArea()
        }
        // The search field in the hidden pane would otherwise keep the keyboard over the open item's page.
        .onChange(of: isPaneHidden) {
            if isPaneHidden {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
        .onChange(of: isPortrait) { userHidListPane = nil }
        // The user selects a tab in the pane, so the pane stays visible, even if the selected tab has an item open.
        .onChange(of: tab) { if isWide { userHidListPane = false } }
        .onChange(of: tab, initial: true) { user.shownTab = tab }
        // In portrait, opening an item or its files hides the pane again.
        .onChange(of: user.open) { old, new in
            if isPortrait, new[tab] != nil, new[tab] != old[tab] { userHidListPane = nil }
        }
        .onChange(of: Set(user.files.keys)) { old, new in
            if isPortrait, new.subtracting(old).contains(tab) { userHidListPane = nil }
        }
        // The diff loads here, and not in a page, because a page's task stops when another page covers it.
        .task(id: user.files[tab].map(ObjectIdentifier.init)) { await user.files[tab]?.run() }
        // For a small repository, the archive download starts as soon as the pull request's page opens.
        .task(id: user.openFiles[tab].map(ObjectIdentifier.init)) { await user.openFiles[tab]?.followArchiveEarly() }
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
        .environment(\.signImageURL, SignImageURLAction { [client = store.client] image, page in
            await client.loadableURL(for: image, on: page)
        })
        .onChange(of: link, initial: true) { followIncomingLink() }
        // Observes `lastRefresh` because `hasLoaded` becomes true before the repositories load.
        .onChange(of: store.lists(of: user.owner).lastRefresh) {
            followIncomingLink()
            if UIApplication.shared.applicationState != .background { push.saveShownStates() }
        }
        // A change of owner rebuilds the tabs. The Repositories tab's path is stored outside the
        // tabs, so `onChange` empties it.
        .onChange(of: user.owner) { repositoryPath = [] }
        .sheet(isPresented: $isIgnoreListShown) {
            IgnoredRepositoriesView(ignoreList: user.ignoreList, known: store.knownRepositories)
        }
        .sheet(isPresented: $isRelaysShown) { RelaysView(model: relays) }
        .sheet(isPresented: $isNotificationsShown, onDismiss: relays.relays.updateNotifications) { NotificationsView(model: push) }
        .modifier(RelayQuestionAlert(
            relays: relays, push: push, isCovered: isIgnoreListShown || isRelaysShown || isNotificationsShown
        ))
        .alert("Couldn't Open the Link", isPresented: Binding { linkError != nil } set: { if !$0 { linkError = nil } }) {
            Button("OK") {}
        } message: {
            Text(linkError ?? "")
        }
    }

    /// Shows the open item's page beside the list pane, or the changed files when they're open.
    ///
    /// One page fades into the other. When the files open, the list pane pushes the pull request's page.
    /// If the page also slid on this side, it would move in two places at once.
    private func detail(isPaneHidden: Bool) -> some View {
        let files = user.files[tab]
        // The transition has its own animation, so only the opacity animates. An `animation` modifier would also
        // animate the new page's first layout, and the page would grow into place.
        let crossfade = AnyTransition.opacity.animation(.easeInOut(duration: Theme.crossfadeDuration))
        return withFiles(of: tab) {
            ZStack {
                if let files {
                    NavigationStack {
                        FilesChangedPage(files: files, store: store)
                            .toolbar { sidebarButton(isPaneHidden: isPaneHidden) }
                    }
                    .transition(crossfade)
                } else {
                    NavigationStack {
                        Group {
                            if let key = user.open[tab] {
                                ItemPage(key: key, store: store)
                            } else {
                                ContentUnavailableView("No Pull Request or Issue Selected", systemImage: "tray")
                            }
                        }
                        .toolbar { sidebarButton(isPaneHidden: isPaneHidden) }
                    }
                    // When the open item changes, the stack resets to the new item's page.
                    .id(user.open[tab])
                    .transition(crossfade)
                }
            }
        }
    }

    /// Adds the button that hides or shows the list pane. While nothing is open, the pane always shows,
    /// so the toolbar omits the button.
    @ToolbarContentBuilder
    private func sidebarButton(isPaneHidden: Bool) -> some ToolbarContent {
        if user.open[tab] != nil {
            ToolbarItem(placement: .topBarLeading) {
                Button(isPaneHidden ? "Show Sidebar" : "Hide Sidebar", systemImage: "sidebar.leading") {
                    userHidListPane = !isPaneHidden
                }
            }
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Inbox", systemImage: "tray", value: .inbox) {
                stack(.inbox) {
                    InboxView(user: user, open: $user.open[.inbox]) {
                        AccountMenu(
                            model: accounts, owners: user.owners, owner: $user.owner, relayNeedsAttention: relays.needsAttention,
                            showIgnoredRepositories: { isIgnoreListShown = true }, showRelays: { isRelaysShown = true },
                            showNotifications: { isNotificationsShown = true }
                        )
                    }
                }
            }
            Tab("Repositories", systemImage: "book.closed", value: .repositories) {
                stack(.repositories) { RepositoriesView(user: user) }
            }
            Tab("Search", systemImage: "magnifyingglass", value: .search) {
                stack(.search) {
                    SearchView(user: user, open: $user.open[.search])
                }
            }
        }
    }

    /// Returns the navigation stack of `tab`, with `list` as its first page.
    private func stack(_ tab: AppTab, @ViewBuilder list: () -> some View) -> some View {
        withFiles(of: tab) {
            NavigationStack(path: path(of: tab)) {
                list().navigationDestination(for: TabPage.self) { page in
                    switch page {
                    case .repository(let repository):
                        RepositoryPage(repository: repository, store: store, login: user.owner, open: $user.open[tab])
                    case .item(let key):
                        // When the open item changes, the new `id` resets `ItemPage` and closes any page that a row pushed.
                        ItemPage(key: key, store: store).id(key)
                    case .files:
                        if let files = user.files[tab] { FilesChangedPage(files: files, store: store) }
                    }
                }
            }
        }
    }

    /// Returns a binding to the pages above the list of `tab`. SwiftUI sets the binding only when the
    /// user pushes a page or goes back, so a change of width never closes the open item or its files.
    private func path(of tab: AppTab) -> Binding<[TabPage]> {
        let isWide = sizeClass == .regular
        let path = TabPage.path(
            repositories: tab == .repositories ? repositoryPath : [], open: user.open[tab],
            showsFiles: user.files[tab] != nil, isWide: isWide
        )
        return Binding {
            path
        } set: { new in
            if tab == .repositories {
                repositoryPath = new.compactMap { if case .repository(let repository) = $0 { repository } else { nil } }
            }
            switch TabPage.closed(from: path, to: new, isWide: isWide) {
            case .item: user.open[tab] = nil
            case .files: user.files[tab] = nil
            case nil: break
            }
        }
    }

    /// Sets the `tabFiles` environment value of `content` to the changed files of `tab`. Every
    /// page reads the files from the environment, so only this function refers to `UserModel`.
    private func withFiles(of tab: AppTab, @ViewBuilder _ content: () -> some View) -> some View {
        content().environment(\.tabFiles, TabFiles(user: user, tab: tab))
    }

    // MARK: Links

    /// Follows the link that another app or a notification opened, then clears it.
    private func followIncomingLink() {
        guard let url = link else { return }
        link = nil
        // A sheet would cover the link's page, and an alert can't open over a sheet.
        isIgnoreListShown = false
        isRelaysShown = false
        isNotificationsShown = false
        follow(url)
    }

    /// Opens the target of `url` in the app, on the tab and page that show it, or in the browser
    /// when the app can't show it.
    private func follow(_ url: URL) {
        let lists = store.lists(of: user.owner)
        switch LinkRoute(url: url, open: user.open[tab], repositories: lists.repositories, hasLoadedLists: lists.lastRefresh != nil) {
        case .item(let key, let target):
            if store.pullRequest(key) == nil, store.issue(key) == nil {
                Task { await resolve(key, target: target) }
            } else {
                show(key, target: target)
            }
        case .repository(let repository):
            tab = .repositories
            // Closes the item that the tab had open, so the repository's list shows.
            user.open[.repositories] = nil
            repositoryPath = [repository]
        case .waitForLists:
            link = url
        case .stack(let repository, let number):
            Task { await showStack(number, in: repository) }
        case .relay(.join(let tenant)):
            linkError = relays.relays.refusal(of: tenant)
            if linkError == nil { relays.linkedTenant = tenant }
        case .relay(.session), .relay(.setup):
            // The browser sheet receives the session link of every sign-in that Hermes starts. A session link that arrives
            // here came from somewhere else.
            linkError = "Hermes didn't ask for this relay link. To join a relay, open the link that its owner sent you. To set one up, use Hermes on a Mac."
        case .browser(let page):
            // Opens the route's page instead of `url`, because iOS would send a `hermes://` link back to the app.
            UIApplication.shared.open(page)
        case .unreadable:
            linkError = "Hermes can't open \(url.absoluteString)."
        }
    }

    /// Opens the page of a pull request or an issue in the current tab, or in the Inbox when the
    /// current tab can't push a page. With a `target`, it also opens the pull request's changed
    /// files at that place.
    private func show(_ key: ItemKey, target: DeepLink.PullRequestTarget? = nil) {
        // The Repositories tab starts on its list of repositories, which doesn't push a page on a narrow screen.
        if tab == .repositories && repositoryPath.isEmpty && sizeClass != .regular { tab = .inbox }
        user.open[tab] = key
        if let target, let pullRequest = store.pullRequest(key) { user.showFiles(of: pullRequest, in: tab, at: target) }
    }

    /// Fetches the item for `key` from GitHub, and opens it with `show(_:target:)`.
    private func resolve(_ key: ItemKey, target: DeepLink.PullRequestTarget? = nil) async {
        do {
            let item = try await store.client.item(key)
            switch item {
            case .pullRequest(let pullRequest):
                // Stores the pull request under the key that GitHub returned, because a link can write
                // the repository's name in a different letter case.
                store.store(item, for: pullRequest.key)
                show(pullRequest.key, target: target)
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
    @State private var wasInBackground = false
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
                    if phase == .background { wasInBackground = true }
                    guard phase == .active else { return }
                    // The relays are disconnected in the background, so the lists can be out of date even if they loaded seconds ago.
                    Task { [wasInBackground] in
                        if wasInBackground { await store.refresh(login) } else { await store.refreshIfStale(login) }
                    }
                    wasInBackground = false
                }
        }
    }
}
#endif
