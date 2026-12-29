#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The Repositories tab. It lists the account's repositories that have an open pull request
/// or an open issue, and a tap on a repository lists its pull requests and its issues. Swiping
/// a repository shows an Ignore button.
struct RepositoriesView: View {
    let user: UserModel

    var body: some View {
        let store = user.github
        let login = user.owner
        let sections = repositorySections(
            repositories: user.repositories, pullRequests: user.pullRequests, showingAllBots: true
        )

        List {
            RefreshError(store: store, login: login)
            ForEach(sections) { section in
                NavigationLink(value: TabPage.repository(section.ref)) { RepositoryRow(section: section) }
                    .swipeActions {
                        Button("Ignore", systemImage: "eye.slash") { user.ignoreList.repositories.insert(section.ref) }
                    }
            }
        }
        .listStyle(.plain)
        .overlay {
            LoadState(store: store, login: login, isEmpty: sections.isEmpty) {
                ContentUnavailableView(
                    "No Repositories", systemImage: "book.closed",
                    description: Text("No repository in this account has an open pull request or an open issue.")
                )
            }
        }
        .navigationTitle("Repositories")
        .navigationSubtitle(user.organization)
    }
}

/// The lists that a repository's page can show.
private enum RepositoryList: Hashable {
    case pullRequests, issues
}

/// One repository's open pull requests or open issues, with a control that switches between
/// the two lists.
struct RepositoryPage: View {
    let repository: RepositoryRef
    let store: GitHubStore
    let login: String
    @Binding var open: ItemKey?
    @State private var list: RepositoryList

    init(repository: RepositoryRef, store: GitHubStore, login: String, open: Binding<ItemKey?>) {
        self.repository = repository
        self.store = store
        self.login = login
        _open = open
        // The page opens on Issues when the repository's list of open pull requests is empty.
        let section = Self.section(of: repository, in: store, login: login)
        var list = section?.groups.isEmpty ?? true ? RepositoryList.issues : .pullRequests
        if ["issues", "issue"].contains(Demo.screen) { list = .issues }
        _list = State(initialValue: list)
    }

    var body: some View {
        let section = Self.section(of: repository, in: store, login: login)
        // Nil until the repository's record or its first page of issues loads.
        let issueCount = store.openIssueCount(of: repository)
        let issues = store.issueList(of: repository)
        // True once the whole list has loaded and it's empty.
        let hasNoIssues = issues.keys.isEmpty && !issues.hasNextPage && !issues.isLoading && issues.error == nil

        List {
            RefreshError(store: store, login: login)
            switch list {
            case .pullRequests: PullRequestRows(groups: section?.groups ?? [], open: $open)
            case .issues: IssueRows(repository: repository, store: store, open: $open)
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            switch list {
            case .pullRequests where section?.groups.isEmpty ?? true:
                ContentUnavailableView(
                    "No Pull Requests", systemImage: "arrow.triangle.pull",
                    description: Text("This repository has no open pull requests.")
                )
            case .issues where hasNoIssues:
                ContentUnavailableView(
                    "No Open Issues", systemImage: "smallcircle.filled.circle",
                    description: Text("This repository has no open issues.")
                )
            default:
                EmptyView()
            }
        }
        // The headers of an inset grouped list scroll away with the rows. The control is in a safe area
        // inset so that it stays on screen.
        .safeAreaInset(edge: .top, spacing: 0) {
            Picker("List", selection: $list) {
                Text("Pull Requests (\(section?.shownPullRequestCount ?? 0))").tag(RepositoryList.pullRequests)
                Text(issueCount.map { "Issues (\($0))" } ?? "Issues").tag(RepositoryList.issues)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, Theme.rowGlyphSpacing)
            .background(Color(.systemGroupedBackground))
        }
        .navigationTitle(repository.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Returns the repository's section in the list of repositories, or nil when the repository has no
    /// open pull request and no open issue.
    private static func section(of repository: RepositoryRef, in store: GitHubStore, login: String) -> RepositorySection? {
        repositorySections(
            repositories: store.repositories(of: login), pullRequests: store.openPullRequests(of: login),
            showingAllBots: true
        ).first { $0.ref == repository }
    }
}
#endif
