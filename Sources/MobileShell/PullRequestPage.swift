#if os(iOS)
import ChecksUI
import GitHubKit
import HermesUI
import StateKit
import SwiftUI

/// The pages that a row of the pull request page pushes. The Files changed row opens the
/// changed files instead, through the `tabFiles` environment value.
enum PullRequestRoute: Hashable {
    case checks, stack
}

/// A pull request's overview: its title and status line, the Review button and the Merge menu, the
/// rows that open its files, checks, and stack, then its description and timeline. The comment box
/// is at the bottom of the page. The page reads everything it shows from the store.
struct PullRequestPage: View {
    let key: ItemKey
    let store: GitHubStore
    /// The page that a row pushed.
    @State private var pushed: PullRequestRoute? = Demo.showsChecks ? .checks : Demo.screen == "stack" ? .stack : nil
    @Environment(\.isDemo) private var isDemo
    @Environment(\.tabFiles) private var files
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            // The store contains every pull request that the user opens from a list or a link.
            if let pullRequest = store.pullRequest(key) { page(pullRequest) }
        }
        .showing(.pullRequest(key), in: store)
        .onChange(of: files?.user.linkedStack, initial: true) { _, linked in
            guard linked == key else { return }
            pushed = .stack
            files?.user.linkedStack = nil
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $pushed) { route in
            if let pullRequest = store.pullRequest(key) {
                switch route {
                case .checks:
                    let commit = CommitKey(repository: key.repository, oid: pullRequest.headOID)
                    ChecksList(
                        repository: key.repository, commitOID: pullRequest.headOID,
                        requiredChecks: store.requiredChecks(of: pullRequest), store: store,
                        initiallyOpened: Demo.openedCheck(in: store.checks[commit]?.checks ?? [])
                    )
                case .stack:
                    StackPage(pullRequest: pullRequest, store: store)
                }
            }
        }
    }

    private func page(_ pullRequest: PullRequest) -> some View {
        ConversationScroll(commentCount: store.details[key].map(PullRequestTimeline.commentCount) ?? 0) {
            header(pullRequest)
            ReviewAndMerge(pullRequest: pullRequest, store: store)
            rows(pullRequest)
            PullRequestTimeline(pullRequest: pullRequest, store: store)
        }
        .commentBox(on: key, subjectID: pullRequest.id)
        .defaultScrollAnchor(Demo.screen == "timeline" ? .bottom : .top)
        // The reload runs in its own task, so it finishes even if SwiftUI cancels the `refreshable` task.
        .refreshable { await Task { await refresh() }.value }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { ItemMenu(url: pullRequest.url, title: pullRequest.title) }
        }
    }

    private func header(_ pullRequest: PullRequest) -> some View {
        ItemHeader(key: key, title: pullRequest.title, author: pullRequest.author, updatedAt: pullRequest.updatedAt) {
            Text(verbatim: "\(pullRequest.headRefName) → \(pullRequest.baseRefName)")
                .font(Theme.Fonts.chip)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .accessibilityLabel("\(pullRequest.headRefName) into \(pullRequest.baseRefName)")
            StatusLine(status(of: pullRequest))
        }
    }

    private func status(of pullRequest: PullRequest) -> PullRequestStatus {
        let viewer = files?.user.login ?? ""
        return pullRequestStatus(
            of: pullRequest, viewer: viewer, signals: store.attention(of: viewer), readiness: store.readiness[key],
            checks: store.checks[CommitKey(repository: key.repository, oid: pullRequest.headOID)]?.checks ?? []
        )
    }

    private func rows(_ pullRequest: PullRequest) -> some View {
        VStack(spacing: 0) {
            row("Files changed", action: { files?.show(pullRequest) }) {
                let counts = DiffCounts(additions: pullRequest.additions, deletions: pullRequest.deletions)
                // A row that can't fit the viewed count shows only the additions and deletions.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Theme.rowGlyphSpacing) {
                        if let viewed = store.viewedPaths(of: key) {
                            Text("\(viewed.count) of \(pullRequest.changedFileCount) viewed")
                        }
                        counts
                    }
                    counts
                }
            }
            Divider().padding(.leading, Theme.cardPadding)
            row("Checks", action: { pushed = .checks }) {
                ChecksCount(
                    repository: key.repository, commitOID: pullRequest.headOID,
                    requiredChecks: store.requiredChecks(of: pullRequest), store: store
                )
            }
            if let stack = pullRequest.stack {
                Divider().padding(.leading, Theme.cardPadding)
                row("Stack \(stack.position) of \(stack.size)", action: { pushed = .stack }) {
                    Text(verbatim: "→ \(stack.baseRefName)").lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .card()
    }

    private func row(
        _ title: String, action: @escaping () -> Void, @ViewBuilder summary: () -> some View
    ) -> some View {
        // At an accessibility text size, the title and the summary don't fit side by side, so the summary is under the title.
        let isStacked = typeSize.isAccessibilitySize
        let layout = isStacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: Theme.rowGlyphSpacing))
        return Button(action: action) {
            HStack(spacing: Theme.rowGlyphSpacing) {
                layout {
                    // When the title and summary are side by side, the title stays on one line. In a narrow row, the
                    // summary wraps or shows fewer values.
                    Text(title).font(Theme.Fonts.rowTitle).fixedSize(horizontal: !isStacked, vertical: true)
                    HStack(spacing: Theme.rowGlyphSpacing) { summary() }
                        .font(Theme.Fonts.rowSummary)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(isStacked ? .leading : .trailing)
                        .frame(maxWidth: .infinity, alignment: isStacked ? .leading : .trailing)
                }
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

    private func refresh() async {
        if isDemo { return }
        await store.refetch(key)
        await store.loadDetail(key)
        if let head = store.pullRequest(key)?.headOID {
            await store.loadChecks(CommitKey(repository: key.repository, oid: head))
        }
    }
}

/// The toolbar menu on the pull request and issue pages.
struct ItemMenu: View {
    let url: URL
    let title: String

    var body: some View {
        Menu("More", systemImage: "ellipsis") { LinkActions(url: url, title: title) }
    }
}

/// The actions that share, copy, and open the github.com link of a pull request or an issue.
/// The toolbar menu on a page and the long-press menu on a list row both show these actions.
struct LinkActions: View {
    let url: URL
    /// The item's title, which the share sheet shows above the link.
    let title: String

    var body: some View {
        ShareLink(item: url, preview: SharePreview(title)) { Label("Share…", systemImage: "square.and.arrow.up") }
        Button("Copy Link", systemImage: "link") { UIPasteboard.general.url = url }
        // Calls `UIApplication.open` instead of `openURL`, because the app's `openURL` action opens a
        // pull request link in the app.
        Button("Open on GitHub", systemImage: "arrow.up.forward.square") { UIApplication.shared.open(url) }
    }
}

extension View {
    /// Clips the view to a rounded rectangle and draws a hairline border around it.
    func card() -> some View {
        clipShape(RoundedRectangle(cornerRadius: Theme.cardCornerRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardCornerRadius).strokeBorder(.separator))
    }
}
#endif
