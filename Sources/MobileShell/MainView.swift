#if os(iOS)
import AccountsUI
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

enum AppTab: Hashable {
    case inbox, repositories, search
}

/// The app for one signed-in user. It shows the tabs and the pull request that a tab has open.
///
/// On a narrow screen, a tab pushes its open pull request onto its own navigation stack. On a
/// wide screen, such as an unfolded phone or an iPad, the tabs are in a pane
/// `Theme.listPaneWidth` wide, with the tab bar under the list, and the open pull request
/// fills the rest of the screen.
struct MainView: View {
    private let accounts: AccountsModel
    @Bindable private var user: UserModel
    @State private var tab: AppTab
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var store: GitHubStore { user.github }

    init(accounts: AccountsModel, user: UserModel) {
        self.accounts = accounts
        self.user = user
        var tab = AppTab.inbox
        #if DEBUG
        if ProcessInfo.processInfo.environment["HERMES_SCREEN"] == "repositories" { tab = .repositories }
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
                NavigationStack {
                    if let key = user.open[tab] {
                        PullRequestPlaceholder(key: key, store: store)
                    } else {
                        ContentUnavailableView("No Pull Request Selected", systemImage: "arrow.triangle.pull")
                    }
                }
            }
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Inbox", systemImage: "tray", value: .inbox) {
                NavigationStack {
                    InboxView(store: store, owner: user.owner, viewer: user.login, open: $user.open[.inbox])
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                AccountMenu(model: accounts, owners: user.owners, owner: $user.owner)
                            }
                        }
                }
            }
            Tab("Repositories", systemImage: "book.closed", value: .repositories) {
                NavigationStack {
                    RepositoriesView(store: store, login: user.owner, open: $user.open[.repositories])
                }
            }
            Tab("Search", systemImage: "magnifyingglass", value: .search) {
                ContentUnavailableView(
                    "Search", systemImage: "magnifyingglass", description: Text("This build can't search yet.")
                )
            }
        }
    }

}

extension View {
    /// Pushes the tab's open pull request above this list of pull requests, except in the list
    /// pane, where the pull request shows beside the pane.
    ///
    /// The list itself declares the destination, so the tab's navigation stack pushes the pull
    /// request above the list at any depth.
    func pushing(_ open: Binding<ItemKey?>, in store: GitHubStore) -> some View {
        modifier(PushesOpenPullRequest(open: open, store: store))
    }
}

private struct PushesOpenPullRequest: ViewModifier {
    @Binding var open: ItemKey?
    let store: GitHubStore
    @Environment(\.isListPane) private var isListPane

    func body(content: Content) -> some View {
        content.navigationDestination(item: isListPane ? .constant(nil) : $open) { key in
            PullRequestPlaceholder(key: key, store: store)
        }
    }
}

/// A pull request's title and number. It stands in for the pull request page.
private struct PullRequestPlaceholder: View {
    let key: ItemKey
    let store: GitHubStore

    var body: some View {
        ContentUnavailableView {
            Label(store.pullRequest(key)?.title ?? "Pull Request", systemImage: "arrow.triangle.pull")
        } description: {
            Text(verbatim: "\(key.repository.name)#\(key.number)")
        }
        .navigationTitle(Text(verbatim: "#\(key.number)"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension EnvironmentValues {
    /// True in the list pane beside the open pull request, where rows have less room.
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
