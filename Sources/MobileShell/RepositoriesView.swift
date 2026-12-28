#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The Repositories tab. It lists the account's repositories that have an open pull request,
/// and a tap on a repository lists its pull requests.
struct RepositoriesView: View {
    let store: GitHubStore
    /// The owner whose repositories the tab lists.
    let login: String
    @Binding var open: ItemKey?

    var body: some View {
        let sections = repositorySections(
            repositories: store.repositories(of: login), pullRequests: store.openPullRequests(of: login),
            showingAllBots: false, includingEmpty: false
        )

        List {
            RefreshError(store: store, login: login)
            ForEach(sections) { section in
                NavigationLink(value: section.ref) {
                    Label(section.ref.name, systemImage: section.isPrivate ? "lock" : "book.closed")
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .badge(section.shownPullRequestCount)
            }
        }
        .listStyle(.plain)
        .overlay {
            LoadState(store: store, login: login, isEmpty: sections.isEmpty) {
                ContentUnavailableView(
                    "No Repositories", systemImage: "book.closed",
                    description: Text("No repository in this account has an open pull request.")
                )
            }
        }
        .navigationTitle("Repositories")
        .navigationSubtitle(login)
        .navigationDestination(for: RepositoryRef.self) { repository in
            RepositoryPullRequests(
                section: sections.first { $0.ref == repository }, repository: repository, store: store, login: login,
                open: $open
            )
        }
    }
}

/// One repository's open pull requests.
private struct RepositoryPullRequests: View {
    /// Nil once the repository has no open pull request.
    let section: RepositorySection?
    let repository: RepositoryRef
    let store: GitHubStore
    let login: String
    @Binding var open: ItemKey?

    var body: some View {
        List {
            RefreshError(store: store, login: login)
            PullRequestRows(groups: section?.groups ?? [], open: $open)
        }
        .listStyle(.plain)
        .overlay {
            if section?.groups.isEmpty ?? true {
                ContentUnavailableView("No Pull Requests", systemImage: "arrow.triangle.pull", description: Text(emptyDescription))
            }
        }
        .navigationTitle(repository.name)
        .navigationBarTitleDisplayMode(.inline)
        .pushing($open, in: store)
    }

    private var emptyDescription: String {
        switch section?.hiddenBotCount ?? 0 {
        case 0: "This repository has no open pull requests."
        case 1: "1 bot pull request is hidden. The Inbox's Bots filter lists it."
        case let count: "\(count) bot pull requests are hidden. The Inbox's Bots filter lists them."
        }
    }
}
#endif
