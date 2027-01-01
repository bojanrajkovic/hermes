#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The Search tab. Its rows depend on the text:
///
/// - For words, the tab lists the owner's loaded pull requests and issues with a matching title.
///   The "On GitHub" section under them lists the results of GitHub's search.
/// - For a reference such as `repo#123`, the tab lists the pull request or issue with that number,
///   or a row that loads it from GitHub when the store doesn't have it.
/// - For a pasted link, the tab lists a row that opens the link's target.
struct SearchView: View {
    /// The tab searches the pull requests and issues of this user's selected owner.
    private let user: UserModel
    /// The pull request or issue that the tab has open.
    @Binding private var open: ItemKey?
    @State private var text = Demo.screen == "search" ? "relay" : ""
    @State private var gitHub: GitHubSearchModel
    @Environment(\.openURL) private var openURL
    @Environment(\.isListPane) private var isListPane

    init(user: UserModel, open: Binding<ItemKey?>) {
        self.user = user
        _open = open
        _gitHub = State(initialValue: GitHubSearchModel(client: user.github.client))
    }

    var body: some View {
        let query = SearchQuery(text)
        let ignored = user.ignoreList.inForce
        let results = user.github.search(query, in: user.owner, ignoring: ignored)
        let found = gitHub.results.map { unlistedResults(of: $0, for: text, listed: results, ignoring: ignored) }
        let hasRows = found.map { !$0.items.hits.isEmpty || $0.items.nextCursor != nil || !$0.repositories.isEmpty } ?? false
        let showsGitHub = gitHub.isLoading || gitHub.error != nil || hasRows
        let gitHubText: String? = if case .text(let words) = query { gitHubSearchText(for: words, in: user.owner) } else { nil }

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
            if showsGitHub { gitHubSection(found) }
        }
        .listStyle(.plain)
        .overlay {
            if results.isEmpty, !showsGitHub { emptyState(for: query) }
        }
        .navigationTitle("Search")
        .navigationSubtitle(user.organization)
        .searchable(
            text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search GitHub or type repo#123"
        )
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onChange(of: gitHubText, initial: true) { gitHub.search(for: gitHubText, after: .milliseconds(500)) }
        .onSubmit(of: .search) { gitHub.search(for: gitHubText) }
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

    /// Returns the section for GitHub's search. It shows the results, a spinner while a page loads, and the last error.
    /// - Parameter found: The results to show. Nil until the first page loads.
    private func gitHubSection(_ found: GitHubSearchResults?) -> some View {
        Section {
            ForEach(found?.items.hits ?? []) { hit in
                Button {
                    // The app's `openURL` action loads the item from GitHub, as it does for an `unloaded` row.
                    openURL(hit.key.appURL)
                } label: {
                    ItemRow(title: hit.title, updatedAt: hit.updatedAt) {
                        HitGlyph(kind: hit.kind)
                    } details: {
                        Text(verbatim: "\(hit.key.repository.name) #\(hit.key.number)")
                            .monospacedDigit().lineLimit(1).truncationMode(.middle)
                        Text(hit.author ?? "ghost").lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
                .tint(.primary)
                .contextMenu {
                    // A search hit has no link of its own, so the row builds the item's github.com link.
                    let kind = if case .issue = hit.kind { "issues" } else { "pull" }
                    if let url = URL(string: "https://github.com/\(hit.key.repository)/\(kind)/\(hit.key.number)") {
                        LinkActions(url: url, title: hit.title)
                    }
                }
                .listRowBackground(open == hit.key ? Theme.openRowFill : nil)
            }
            if let error = gitHub.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(Theme.Fonts.rowMeta)
                    .foregroundStyle(.secondary)
            }
            if let items = found?.items, items.nextCursor != nil {
                HStack(spacing: Theme.rowGlyphSpacing) {
                    Button("Show More") { gitHub.showMore() }.foregroundStyle(.tint).disabled(gitHub.isLoading)
                    if gitHub.isLoading { ProgressView() }
                    Spacer(minLength: 4)
                    Text("\(items.totalCount) results").monospacedDigit().foregroundStyle(.secondary)
                }
                .font(Theme.Fonts.rowMeta)
            }
            ForEach(found?.repositories ?? []) { repository in
                action(
                    "\(repository.ref)", detail: repository.description,
                    systemImage: repository.isPrivate ? "lock" : "book.closed", truncation: .tail
                ) {
                    openURL(repository.ref.appURL)
                }
                .contextMenu {
                    if let url = URL(string: "https://github.com/\(repository.ref)") {
                        LinkActions(url: url, title: "\(repository.ref)")
                    }
                }
            }
        } header: {
            HStack(spacing: Theme.rowGlyphSpacing) {
                Text("On GitHub")
                if gitHub.isLoading, found == nil { ProgressView() }
            }
        }
    }

    /// Returns a row that runs `perform` on a tap. The Search tab uses it for a pasted link, a repository, and a
    /// reference to an item that isn't loaded.
    private func action(
        _ title: String, detail: String?, systemImage: String, truncation: Text.TruncationMode = .middle,
        perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.Fonts.rowTitle).foregroundStyle(Color(.label))
                    if let detail {
                        Text(detail).font(Theme.Fonts.rowMeta).foregroundStyle(.secondary).lineLimit(1).truncationMode(truncation)
                    }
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
                description: Text("Type words to search for, or a reference such as repo#123.")
            )
        case .text:
            ContentUnavailableView(
                "No Results", systemImage: "magnifyingglass",
                description: Text(
                    verbatim: "GitHub found no matching pull request, issue, or repository. The search covers \(user.owner)'s repositories unless you add repo:owner/name, org:name, or user:name."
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

/// The icon for the state of a pull request or issue that GitHub's search found.
private struct HitGlyph: View {
    let kind: ItemHit.Kind

    var body: some View {
        switch kind {
        case .pullRequest(let state):
            Image(systemName: state.symbol).foregroundStyle(state.tint).accessibilityLabel("\(state.label) pull request")
        case .draftPullRequest:
            Image(systemName: "pencil.line").foregroundStyle(.secondary).accessibilityLabel("Draft pull request")
        case .issue(let state):
            IssueStateGlyph(state: state)
        }
    }
}
#endif
