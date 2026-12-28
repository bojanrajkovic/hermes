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

/// A pull request's overview: its title and badges, the Review button and the Merge menu, the
/// rows that open its files, checks, and stack, then its description and timeline. It reads
/// everything it shows from the store.
struct PullRequestPage: View {
    let key: ItemKey
    let store: GitHubStore
    /// The page that a row pushed.
    @State private var pushed: PullRequestRoute? = Demo.screen == "checks" ? .checks : Demo.screen == "stack" ? .stack : nil
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.isListPane) private var isListPane
    @Environment(\.isDemo) private var isDemo
    @Environment(\.tabFiles) private var files

    /// True in the pane beside the lists, where the title row has room for the Open on GitHub button.
    private var isDetailPane: Bool { sizeClass == .regular }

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
        .navigationDestination(isPresented: areFilesPushed) {
            if let shown = files?.shown { FilesChangedPage(files: shown, store: store) }
        }
        .navigationDestination(item: $pushed) { route in
            if let pullRequest = store.pullRequest(key) {
                switch route {
                case .checks:
                    ChecksList(
                        repository: key.repository, commitOID: pullRequest.headOID,
                        requiredChecks: store.requiredChecks(of: pullRequest), store: store
                    )
                case .stack:
                    StackPage(pullRequest: pullRequest, store: store)
                }
            }
        }
    }

    /// Whether this page pushes the changed files. True on a narrow screen. On a wide
    /// screen, they show beside the list pane, and this page moves to that pane.
    private var areFilesPushed: Binding<Bool> {
        // On a narrow screen, this page is in the tab's stack. When the screen becomes wide, the
        // tab becomes the list pane and pops this page. That pop must not close the files.
        let pushesFiles = !isDetailPane && !isListPane
        return Binding {
            pushesFiles && files?.shown != nil
        } set: { isPushed in
            if !isPushed, pushesFiles { files?.close() }
        }
    }

    private func page(_ pullRequest: PullRequest) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.cardPadding) {
                header(pullRequest)
                ReviewAndMerge(pullRequest: pullRequest, store: store)
                rows(pullRequest)
                PullRequestTimeline(pullRequest: pullRequest, store: store)
            }
            .padding()
            .frame(maxWidth: Theme.conversationMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(Demo.screen == "timeline" ? .bottom : .top)
        // The reload runs in its own task, so it finishes even if SwiftUI cancels the `refreshable` task.
        .refreshable { await Task { await refresh() }.value }
        // In the detail pane the button is in the title row, so the root page hides its navigation bar.
        .toolbar(isDetailPane ? .hidden : .visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { OpenOnGitHub(url: pullRequest.url) }
        }
    }

    private func header(_ pullRequest: PullRequest) -> some View {
        VStack(alignment: .leading, spacing: Theme.rowGlyphSpacing) {
            HStack(alignment: .top, spacing: Theme.cardPadding) {
                Text("\(Text(pullRequest.title)) \(Text(verbatim: "#\(pullRequest.number)").foregroundStyle(.secondary))")
                    .font(Theme.Fonts.detailTitle)
                    .textSelection(.enabled)
                if isDetailPane {
                    Spacer(minLength: 0)
                    OpenOnGitHub(url: pullRequest.url).font(Theme.Fonts.paneHeading)
                }
            }

            HStack(spacing: Theme.rowMetaSpacing) {
                Text(pullRequest.repository.description).truncationMode(.middle)
                Text(verbatim: "·")
                AvatarView(url: pullRequest.author?.avatarURL)
                Text(pullRequest.author?.login ?? "ghost")
                Text(verbatim: "·")
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    Text("updated \(pullRequest.updatedAt.formatted(.relative(presentation: .named, unitsStyle: .narrow)))")
                }
                .layoutPriority(1)
            }
            .lineLimit(1)
            .font(Theme.Fonts.pageMeta)
            .foregroundStyle(.secondary)

            FlowLayout(spacing: Theme.rowMetaSpacing) {
                PullRequestBadges(pullRequest: pullRequest)
                let checks = StatusKind(pullRequest.checkState)
                Badge(checks.label, systemImage: checks.symbol, tint: checks.tint)
            }
        }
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
                    Text(verbatim: "→ \(stack.baseRefName)").truncationMode(.middle)
                }
            }
        }
        .card()
    }

    private func row(
        _ title: String, action: @escaping () -> Void, @ViewBuilder summary: () -> some View
    ) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.rowGlyphSpacing) {
                // The title always shows in full, so in a narrow row the summary truncates or shows fewer values.
                Text(title).font(Theme.Fonts.rowTitle).fixedSize()
                Spacer(minLength: Theme.rowGlyphSpacing)
                HStack(spacing: Theme.rowGlyphSpacing) { summary() }
                    .font(Theme.Fonts.rowSummary)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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

/// Opens the page of a pull request or an issue on github.com.
struct OpenOnGitHub: View {
    let url: URL

    var body: some View {
        // Calls `UIApplication.open` instead of `openURL`, because the app's `openURL` action opens a
        // pull request link in the app.
        Button("Open on GitHub", systemImage: "arrow.up.forward.square") { UIApplication.shared.open(url) }
            .labelStyle(.iconOnly)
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
