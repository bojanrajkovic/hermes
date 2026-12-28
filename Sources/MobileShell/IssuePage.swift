#if os(iOS)
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// Shows an issue's title, state, and labels, then its description, the pull requests that
/// close it, and its comments. The page is read-only. It reads everything that it shows from
/// the store.
struct IssuePage: View {
    let key: ItemKey
    let store: GitHubStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.isDemo) private var isDemo
    @Environment(\.openURL) private var openURL

    /// True in the pane beside the lists, where the title row has room for the Open on GitHub button.
    private var isDetailPane: Bool { sizeClass == .regular }

    var body: some View {
        Group {
            // The store contains every issue that the user opens from a list, a search, or a link.
            if let issue = store.issue(key) { page(issue) }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func page(_ issue: Issue) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.cardPadding) {
                header(issue)
                conversation(issue)
            }
            .padding()
            .frame(maxWidth: Theme.conversationMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        // The reload runs in its own task, so it finishes even if SwiftUI cancels the `refreshable` task.
        .refreshable { await Task { await refresh() }.value }
        // In the detail pane the button is in the title row, so the page hides its navigation bar.
        .toolbar(isDetailPane ? .hidden : .visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { OpenOnGitHub(url: issue.url) }
        }
        // Loads the description and comments when the page opens, and again when the issue's record changes.
        .task(id: issue.updatedAt) {
            if !isDemo { await store.loadIssueDetailIfStale(key) }
        }
    }

    private func header(_ issue: Issue) -> some View {
        VStack(alignment: .leading, spacing: Theme.rowGlyphSpacing) {
            HStack(alignment: .top, spacing: Theme.cardPadding) {
                Text("\(Text(issue.title)) \(Text(verbatim: "#\(issue.number)").foregroundStyle(.secondary))")
                    .font(Theme.Fonts.detailTitle)
                    .textSelection(.enabled)
                if isDetailPane {
                    Spacer(minLength: 0)
                    OpenOnGitHub(url: issue.url).font(Theme.Fonts.paneHeading)
                }
            }

            HStack(spacing: Theme.rowMetaSpacing) {
                Text(key.repository.description).truncationMode(.middle)
                Text(verbatim: "·")
                AvatarView(url: issue.author?.avatarURL)
                Text(issue.author?.login ?? "ghost")
                Text(verbatim: "·")
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    Text("updated \(issue.updatedAt.formatted(.relative(presentation: .named, unitsStyle: .narrow)))")
                }
                .layoutPriority(1)
            }
            .lineLimit(1)
            .font(Theme.Fonts.pageMeta)
            .foregroundStyle(.secondary)

            FlowLayout(spacing: Theme.rowMetaSpacing) {
                if issue.state == .open {
                    Badge("Open", systemImage: "smallcircle.filled.circle", tint: .green)
                } else {
                    Badge("Closed", systemImage: "checkmark.circle", tint: .purple)
                }
                ForEach(issue.labels, id: \.self) { LabelChip(name: $0.name, hexColor: $0.color) }
            }

            if !issue.assignees.isEmpty {
                let names = issue.assignees.map(\.login).formatted(.list(type: .and))
                Text("Assigned to \(Text(names).foregroundStyle(.primary).fontWeight(.semibold))")
                    .font(Theme.Fonts.pageMeta)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Shows the description, the linked pull requests, and the comments. While they load, it
    /// shows a progress row. When the load fails, it shows the error and a Try Again button.
    @ViewBuilder
    private func conversation(_ issue: Issue) -> some View {
        if let detail = store.issueDetails[key] {
            CommentCard(
                author: issue.author, verb: "opened this issue", date: issue.createdAt, markdown: detail.body,
                baseURL: issue.url, emptyText: "No description provided."
            )

            if !issue.linkedPullRequests.isEmpty {
                heading("Linked Pull Requests")
                linkedPullRequests(issue.linkedPullRequests)
            }

            // The heading shows the issue's `commentCount`, as the issue's row does. The count can be
            // higher than the 100 comments that the page loads.
            heading(issue.commentCount == 1 ? "1 Comment" : "\(issue.commentCount) Comments")
            if detail.comments.isEmpty { Text("No comments yet.").foregroundStyle(.secondary) }
            ForEach(detail.comments) { comment in
                CommentCard(
                    author: comment.author, verb: "commented", date: comment.createdAt, markdown: comment.body,
                    baseURL: issue.url
                )
            }
        } else if let error = store.issueDetailErrors[key] {
            ContentUnavailableView {
                Label("Couldn't Load the Issue", systemImage: "exclamationmark.bubble")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { Task { await store.loadIssueDetail(key) } }
            }
        } else {
            HStack(spacing: Theme.rowGlyphSpacing) {
                ProgressView()
                Text("Loading the issue…").foregroundStyle(.secondary)
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(Theme.Fonts.paneHeading).padding(.top, Theme.rowGlyphSpacing)
    }

    /// Lists the pull requests that close the issue, one per row. A tap on a row opens the pull request in the app.
    private func linkedPullRequests(_ pullRequests: [LinkedPullRequest]) -> some View {
        VStack(spacing: 0) {
            ForEach(pullRequests, id: \.number) { linked in
                if linked.number != pullRequests.first?.number { Divider().padding(.leading, Theme.cardPadding) }
                Button {
                    // `LinkedPullRequest` stores only the number, so the link uses the issue's repository.
                    openURL(ItemKey(repository: key.repository, number: linked.number).appURL)
                } label: {
                    HStack(spacing: Theme.rowGlyphSpacing) {
                        Image(systemName: linked.state.symbol)
                            .foregroundStyle(linked.state.tint)
                            .accessibilityLabel(linked.state.label)
                        Text(verbatim: "#\(linked.number)").monospacedDigit().foregroundStyle(.secondary)
                        Text(linked.title).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(Theme.Fonts.pageMeta.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(Theme.cardPadding)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .card()
    }

    private func refresh() async {
        if isDemo { return }
        await store.refetch(key)
        await store.loadIssueDetail(key)
    }
}
#endif
