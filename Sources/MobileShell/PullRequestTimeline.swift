#if os(iOS)
import GitHubKit
import HermesUI
import MarkdownUI
import StateKit
import SwiftUI

/// A pull request's timeline. It shows the description, the requested reviewers, the
/// activity (comments, reviews, and review threads, sorted by date), and then the commits.
///
/// `body` returns its views as siblings, and the page's `VStack` lays them out.
struct PullRequestTimeline: View {
    let pullRequest: PullRequest
    let store: GitHubStore

    var body: some View {
        let key = pullRequest.key
        if let detail = store.details[key] {
            CommentCard(
                author: pullRequest.author, verb: "opened this pull request", date: pullRequest.createdAt,
                markdown: detail.body, baseURL: pullRequest.url,
                subject: ReactionSubject(id: detail.id, key: key, store: store), emptyText: "No description provided."
            )
            if !detail.requestedReviewers.isEmpty { reviewers(detail.requestedReviewers) }

            ForEach(activity(of: detail)) { item in
                switch item {
                case .entry(let entry):
                    CommentCard(
                        author: entry.author, verb: entry.kind.verb, date: entry.date, markdown: entry.body,
                        baseURL: pullRequest.url, subject: ReactionSubject(id: entry.id, key: key, store: store),
                        badge: entry.kind.badge
                    )
                case .thread(let thread):
                    ThreadCard(thread: thread, baseURL: pullRequest.url) { ReactionSubject(id: $0.id, key: key, store: store) }
                }
            }

            Text(detail.commits.count == 1 ? "1 Commit" : "\(detail.commits.count) Commits")
                .font(Theme.Fonts.paneHeading)
                .padding(.top, Theme.rowGlyphSpacing)
            ForEach(detail.commits) { commit in
                HStack(alignment: .firstTextBaseline, spacing: Theme.rowGlyphSpacing) {
                    Text(commit.oid.prefix(7)).font(Theme.Fonts.code).foregroundStyle(.secondary)
                    Text(commit.headline).lineLimit(1)
                }
            }
        } else if let error = store.detailErrors[key] {
            ContentUnavailableView {
                Label("Couldn't Load the Conversation", systemImage: "exclamationmark.bubble")
            } description: {
                Text(error)
            } actions: {
                Button("Try Again") { Task { await store.loadDetail(key) } }
            }
        } else {
            HStack(spacing: Theme.rowGlyphSpacing) {
                ProgressView()
                Text("Loading the conversation…").foregroundStyle(.secondary)
            }
        }
    }

    private func reviewers(_ reviewers: [RequestedReviewer]) -> some View {
        let names = reviewers.map { reviewer in
            switch reviewer {
            case .user(let user): user.login
            case .team(let name, _): name
            }
        }
        return Text("Review requested from \(Text(names.formatted(.list(type: .and))).foregroundStyle(.primary).fontWeight(.semibold))")
            .font(Theme.Fonts.pageMeta)
            .foregroundStyle(.secondary)
    }
}

/// A header line such as "octocat commented 2 hours ago". It is one `Text`, so it wraps on a
/// narrow screen.
private struct Byline: View {
    let author: User?
    let verb: String
    let date: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let login = Text(author?.login ?? "ghost").foregroundStyle(.primary).fontWeight(.semibold)
            let age = date.map { " " + $0.formatted(.relative(presentation: .named)) } ?? ""
            Text("\(login) \(verb)\(age)")
        }
        .font(Theme.Fonts.pageMeta)
        .foregroundStyle(.secondary)
    }
}

/// A card for a description, a comment, or a review. It shows the author and the date above the
/// rendered Markdown. The issue page also draws its description and
/// comments with this card.
struct CommentCard: View {
    let author: User?
    let verb: String
    let date: Date?
    let markdown: String
    let baseURL: URL
    let subject: ReactionSubject
    var badge: (symbol: String, tint: Color)?
    /// The text that the card shows in place of an empty body. When it is nil, as for a review
    /// without a summary, the card shows only its header.
    var emptyText: String?

    var body: some View {
        let isEmpty = markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.rowMetaSpacing) {
                if let badge { Image(systemName: badge.symbol).foregroundStyle(badge.tint).accessibilityHidden(true) }
                Byline(author: author, verb: verb, date: date)
                Spacer(minLength: 0)
                ReactionButton(subject)
            }
            .padding(.horizontal, Theme.cardPadding)
            .padding(.vertical, Theme.rowGlyphSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cardHeaderFill)

            if !isEmpty {
                Divider()
                MarkdownView(markdown: markdown, baseURL: baseURL, sizing: .fitContent).padding(Theme.cardPadding)
            } else if let emptyText {
                Divider()
                Text(emptyText).foregroundStyle(.secondary).padding(Theme.cardPadding)
            }
            ReactionBar(subject)
                .padding([.horizontal, .bottom], Theme.cardPadding)
                // A review without a summary has only the header above the reactions, so the
                // reactions need their own top padding.
                .padding(.top, isEmpty && emptyText == nil ? Theme.cardPadding : 0)
        }
        .card()
    }
}

/// A review thread: the file and line it is on, then its comments, oldest first.
struct ThreadCard: View {
    let thread: ReviewThread
    let baseURL: URL
    /// Returns true for a comment that shows a "New" badge.
    let isNew: (Comment) -> Bool
    let subject: (Comment) -> ReactionSubject
    @State private var isExpanded: Bool

    /// - Parameters:
    ///   - startsExpanded: Whether the card shows its comments at first. By default, a
    ///     resolved thread starts collapsed.
    ///   - subject: Returns the `ReactionSubject` for a comment.
    init(
        thread: ReviewThread, baseURL: URL, startsExpanded: Bool? = nil, isNew: @escaping (Comment) -> Bool = { _ in false },
        subject: @escaping (Comment) -> ReactionSubject
    ) {
        self.thread = thread
        self.baseURL = baseURL
        self.isNew = isNew
        self.subject = subject
        _isExpanded = State(initialValue: startsExpanded ?? !thread.isResolved)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: Theme.rowMetaSpacing) {
                    Text(verbatim: thread.line.map { "\(thread.path):\($0)" } ?? thread.path)
                        .font(Theme.Fonts.chip)
                        .lineLimit(1)
                        .truncationMode(.head)
                    if thread.isResolved { Badge("Resolved", systemImage: "checkmark", tint: .green) }
                    if thread.isOutdated { Badge("Outdated") }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(Theme.Fonts.pageMeta.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, Theme.cardPadding)
                .padding(.vertical, Theme.rowGlyphSpacing)
                .background(Theme.cardHeaderFill)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                ForEach(thread.comments) { comment in
                    Divider()
                    VStack(alignment: .leading, spacing: Theme.rowMetaSpacing) {
                        HStack(spacing: Theme.rowMetaSpacing) {
                            Byline(author: comment.author, verb: "commented", date: comment.createdAt)
                            if isNew(comment) { Badge("New", tint: .red) }
                            Spacer(minLength: 0)
                            ReactionButton(subject(comment))
                        }
                        MarkdownView(markdown: comment.body, baseURL: baseURL, sizing: .fitContent)
                        ReactionBar(subject(comment))
                    }
                    .padding(Theme.cardPadding)
                }
            }
        }
        .card()
    }
}
#endif
