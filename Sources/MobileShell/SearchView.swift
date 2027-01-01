#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The Search tab. Text finds the owner's loaded pull requests and issues by title. For a
/// reference such as `repo#123`, the tab lists the pull request or issue with that number, or
/// a row that loads it from GitHub when the store doesn't have it. For a pasted link, the tab
/// lists a row that opens the link's target.
struct SearchView: View {
    /// The tab searches the pull requests and issues of this user's selected owner.
    let user: UserModel
    /// The pull request or issue that the tab has open.
    @Binding var open: ItemKey?
    @State private var text = Demo.screen == "search" ? "relay" : ""
    @Environment(\.openURL) private var openURL
    @Environment(\.isListPane) private var isListPane

    var body: some View {
        let query = SearchQuery(text)
        let results = user.github.search(query, in: user.owner, ignoring: user.ignoreList.inForce)

        List {
            if case .link = query, let url = URL(string: text.trimmingCharacters(in: .whitespaces)) {
                // The app's `openURL` action shows the link's target, as it does for a link in a comment.
                action("Open Link", detail: url.absoluteString, systemImage: "link") { openURL(url) }
            }
            ForEach(results) { result in
                row(result)
                    // The open item's row stays highlighted while the item is on screen.
                    .listRowBackground(open == result.key ? Theme.openRowFill : nil)
            }
        }
        .listStyle(.plain)
        .overlay {
            if results.isEmpty { emptyState(for: query) }
        }
        .navigationTitle("Search")
        .navigationSubtitle(user.organization)
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Title or repo#123")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }

    @ViewBuilder
    private func row(_ result: SearchResult) -> some View {
        switch result {
        case .pullRequest(let pullRequest):
            Button {
                open = result.key
            } label: {
                PullRequestRow(
                    pullRequest: pullRequest, closedState: pullRequest.state, showsRepository: true,
                    showsLineCounts: !isListPane
                )
            }
            .tint(.primary)
            .contextMenu { LinkActions(url: pullRequest.url, title: pullRequest.title) }
        case .issue(let issue, let repository):
            Button {
                open = result.key
            } label: {
                IssueRow(issue: issue, repositoryName: repository.name)
            }
            .tint(.primary)
            .contextMenu { LinkActions(url: issue.url, title: issue.title) }
        case .unloaded(let key):
            // The app's `openURL` action loads the item from GitHub, and shows an alert when the load fails.
            action("Open \(key)", detail: "Loads the pull request or issue from GitHub", systemImage: "arrow.down.circle") {
                openURL(key.appURL)
            }
        }
    }

    /// Returns a row that runs `perform` on a tap. The Search tab uses it for the rows that don't open a loaded item.
    private func action(_ title: String, detail: String, systemImage: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.Fonts.rowTitle).foregroundStyle(Color(.label))
                    Text(detail).font(Theme.Fonts.rowMeta).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            } icon: {
                Image(systemName: systemImage)
            }
            .padding(.vertical, Theme.rowVerticalPadding)
        }
    }

    @ViewBuilder
    private func emptyState(for query: SearchQuery) -> some View {
        switch query {
        case .empty:
            ContentUnavailableView(
                "Search", systemImage: "magnifyingglass",
                description: Text("Type part of a title, or a reference such as repo#123.")
            )
        case .text:
            ContentUnavailableView(
                "No Results", systemImage: "magnifyingglass",
                description: Text(
                    "No open pull request or loaded issue has a matching title. A repository's issues load when you open its Issues list."
                )
            )
        case .reference(nil, let number):
            ContentUnavailableView(
                "No Results", systemImage: "number",
                description: Text(
                    verbatim: "No loaded pull request or issue has the number \(number). To load a pull request or issue from GitHub, type its repository before the number, as in repo#\(number)."
                )
            )
        case .reference(let name?, let number):
            ContentUnavailableView(
                "No Results", systemImage: "book.closed",
                description: Text(
                    verbatim: "None of \(user.owner)'s repositories match \(name). Type the owner too, as in owner/\(name)#\(number)."
                )
            )
        case .link:
            EmptyView()
        }
    }
}
#endif
