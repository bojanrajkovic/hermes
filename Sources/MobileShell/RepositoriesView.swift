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
            repositories: user.repositories, pullRequests: user.pullRequests, showingAllBots: false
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
        .navigationSubtitle(login)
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
        // A repository with no pull requests starts on Issues. A repository whose pull requests are
        // all hidden bot pull requests starts on Pull Requests, where the empty text says which
        // filter lists them.
        let section = Self.section(of: repository, in: store, login: login)
        let hasPullRequests = section.map { $0.shownPullRequestCount + $0.hiddenBotCount > 0 } ?? false
        var list = hasPullRequests ? RepositoryList.pullRequests : .issues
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
            // The control is the list's pinned section header, so it stays on screen while the rows scroll.
            Section {
                RefreshError(store: store, login: login)
                switch list {
                case .pullRequests: PullRequestRows(groups: section?.groups ?? [], open: $open)
                case .issues: IssueRows(repository: repository, store: store, open: $open)
                }
            } header: {
                Picker("List", selection: $list) {
                    Text("Pull Requests (\(section?.shownPullRequestCount ?? 0))").tag(RepositoryList.pullRequests)
                    Text(issueCount.map { "Issues (\($0))" } ?? "Issues").tag(RepositoryList.issues)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, Theme.rowGlyphSpacing)
                .textCase(nil)
                // Rows scroll under the pinned header, so the header needs an opaque background to hide them.
                .background(Color(.systemBackground))
                .listRowInsets(EdgeInsets())
            }
        }
        .listStyle(.plain)
        .overlay {
            switch list {
            case .pullRequests where section?.groups.isEmpty ?? true:
                ContentUnavailableView(
                    "No Pull Requests", systemImage: "arrow.triangle.pull",
                    description: Text(emptyPullRequests(hiddenBotCount: section?.hiddenBotCount ?? 0))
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
        .navigationTitle(repository.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Returns the repository's section in the list of repositories, or nil when the repository has no
    /// open pull request and no open issue.
    private static func section(of repository: RepositoryRef, in store: GitHubStore, login: String) -> RepositorySection? {
        repositorySections(
            repositories: store.repositories(of: login), pullRequests: store.openPullRequests(of: login),
            showingAllBots: false
        ).first { $0.ref == repository }
    }

    private func emptyPullRequests(hiddenBotCount: Int) -> String {
        switch hiddenBotCount {
        case 0: "This repository has no open pull requests."
        case 1: "1 bot pull request is hidden. The Inbox's Bots filter lists it."
        case let count: "\(count) bot pull requests are hidden. The Inbox's Bots filter lists them."
        }
    }
}
#endif
