#if os(iOS)
import DiffKit
import GitHubKit
import HermesUI
import MarkdownUI
import SwiftUI

/// The horizontal position of a card in its row.
struct CardPlace {
    let rowWidth: CGFloat
    let x: CGFloat
    let width: CGFloat
    /// The edge of the card that has a colored bar: the left one for a card on the old side, and the right one for a
    /// card on the new side. Nil when the card has no bar, because its position already tells the user
    /// which line it belongs to.
    var bar: DiffKit.DiffSide?

    /// Places a card under code that starts at `codeX`. In a narrow row, the card fills the width. In a wide one, it
    /// starts where the code starts.
    init(rowWidth: CGFloat, codeX: CGFloat) {
        self.init(rowWidth: rowWidth, x: 0, width: rowWidth, codeX: codeX)
    }

    /// Places a card under one half of a split row.
    ///
    /// - Parameter codeX: Where the code starts, from the start of the half.
    init(rowWidth: CGFloat, half: DiffKit.DiffSide, codeX: CGFloat) {
        self.init(rowWidth: rowWidth, x: half == .left ? 0 : rowWidth / 2, width: rowWidth / 2, codeX: codeX)
    }

    /// Places a card across the full width of a split row, with a colored bar on the `bar` edge.
    init(rowWidth: CGFloat, bar: DiffKit.DiffSide) {
        self.init(rowWidth: rowWidth, codeX: DiffMetrics.gutterPadding)
        self.bar = bar
    }

    private init(rowWidth: CGFloat, x: CGFloat, width: CGFloat, codeX: CGFloat) {
        let margin = DiffMetrics.gutterPadding
        let inset = width < Theme.cardColumnMinWidth ? margin : codeX
        self.rowWidth = rowWidth
        self.x = x + inset
        self.width = max(min(width - inset - margin, Theme.commentCardMaxWidth), 0)
    }

    @MainActor var space: CardHeights.Space {
        CardHeights.Space(width: width, textSize: UIFont.preferredFont(forTextStyle: .body).pointSize)
    }
}

/// A review thread or a pending comment, as a card under its line on the diff and on a whole-file page.
struct ReviewCardView: View {
    let card: ReviewCard
    let files: ChangedFiles
    let review: ReviewModel
    let place: CardPlace
    /// Tells the card when the diff scrolls too fast to render comments. Nil on a whole-file page.
    var scroll: CardScroll?
    /// Called when the size of the card, with the padding above and below it, changes. The argument is the height.
    var onHeight: (CGFloat) -> Void = { _ in }

    var body: some View {
        ReviewCardContent(card: card, files: files, review: review)
            .environment(\.commentSpace, CommentSpace(heights: files.cardHeights, space: place.space, scroll: scroll))
            .frame(width: place.width)
            .overlay(alignment: place.bar == .left ? .leading : .trailing) {
                if let bar = place.bar {
                    (bar == .left ? DiffColors.removedText : DiffColors.addedText).frame(width: DiffMetrics.changeBarWidth)
                }
            }
            .clipShape(.rect(cornerRadius: Theme.cardCornerRadius))
            .padding(.leading, place.x)
            .padding(.vertical, Theme.rowDetailSpacing)
            .frame(width: place.rowWidth, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            // Observe the whole size, so `onHeight` also runs when only the width changes.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { onHeight($0.height.rounded(.up)) }
    }
}

/// A card's content, with the card's background and border. It fills the width that it is offered.
struct ReviewCardContent: View {
    let card: ReviewCard
    let files: ChangedFiles
    let review: ReviewModel

    var body: some View {
        Group {
            switch card {
            case .thread(let thread, let isCollapsed):
                ThreadComments(thread: thread, isCollapsed: isCollapsed, review: review, baseURL: files.baseURL, isNew: files.isNew)
            case .draft(let draft):
                VStack(alignment: .leading, spacing: 0) {
                    if let anchor = draft.anchor, anchor.start != nil {
                        CardHeader { Text("Comment on \(lineRangeLabel(anchor))") }
                        Divider()
                    }
                    PendingComment(draft: draft, review: review, baseURL: files.baseURL)
                }
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: Theme.cardCornerRadius))
        .clipShape(.rect(cornerRadius: Theme.cardCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardCornerRadius).strokeBorder(.separator))
    }
}

/// Whether the diff scrolls too fast to render the comments that it passes.
@Observable @MainActor
final class CardScroll {
    var isFast = false
}

/// The values that `CommentText` uses to set its height before it renders, and to delay rendering during a
/// fast scroll.
struct CommentSpace {
    let heights: CardHeights
    let space: CardHeights.Space
    let scroll: CardScroll?
}

extension EnvironmentValues {
    @Entry var commentSpace: CommentSpace?
}

/// Shows a comment's Markdown. In a card, the view has an estimated height until the Markdown renders.
private struct CommentText: View {
    let markdown: String
    let baseURL: URL?
    @Environment(\.commentSpace) private var space

    var body: some View {
        if let space {
            EstimatedMarkdownView(
                markdown: markdown, baseURL: baseURL, heights: space.heights.texts, width: space.space.textWidth,
                isScrollFast: space.scroll?.isFast ?? false
            )
            .font(Theme.Fonts.rowSummary)
        } else {
            MarkdownView(markdown: markdown, baseURL: baseURL, sizing: .fitContent)
        }
    }
}

/// The header line of a card, on the fill that the pull request page's cards use.
private struct CardHeader<Content: View>: View {
    var minHeight: CGFloat = 0
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: Theme.rowMetaSpacing) { content }
            .font(Theme.Fonts.pageMeta)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Theme.cardPadding)
            .padding(.vertical, Theme.rowGlyphSpacing)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(Theme.cardHeaderFill)
    }
}

/// One review thread: its comments, the user's pending replies, and the Reply button. A resolved thread has a
/// header that expands and collapses it.
private struct ThreadComments: View {
    let thread: ReviewThread
    let isCollapsed: Bool
    let review: ReviewModel
    let baseURL: URL?
    let isNew: (Comment) -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !isCollapsed {
                ForEach(thread.comments) { comment in
                    self.comment(comment)
                    Divider()
                }
                ForEach(review.layout.replies[thread.id] ?? []) { draft in
                    PendingComment(draft: draft, review: review, baseURL: baseURL)
                    Divider()
                }
                Button {
                    review.open(.reply(threadID: thread.id))
                } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Theme.cardPadding)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Reply to thread")
            }
        }
    }

    @ViewBuilder private var header: some View {
        let range = thread.anchor.flatMap { $0.start == nil ? nil : "Comment on \(lineRangeLabel($0))" }
        if thread.isResolved {
            Button {
                review.expandedThreads.formSymmetricDifference([thread.id])
            } label: {
                CardHeader(minHeight: Theme.tapSize) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(isCollapsed ? 0 : 90)).accessibilityHidden(true)
                    Badge("Resolved", systemImage: "checkmark", tint: .green)
                    if isCollapsed, thread.comments.contains(where: isNew) { Badge("New", tint: .red) }
                    if isCollapsed, let first = thread.comments.first {
                        Text(verbatim: "\(first.author?.login ?? "ghost"): \(first.body.split(whereSeparator: \.isNewline).first ?? "")")
                    } else if let range {
                        Text(range)
                    }
                    Spacer(minLength: 0)
                    if isCollapsed, thread.comments.count > 1 { Text(thread.comments.count, format: .number).monospacedDigit() }
                }
                .lineLimit(1)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isCollapsed ? "Shows the thread" : "Hides the thread")
            if !isCollapsed { Divider() }
        } else if let range {
            CardHeader { Text(range) }
            Divider()
        }
    }

    private func comment(_ comment: Comment) -> some View {
        VStack(alignment: .leading, spacing: Theme.rowMetaSpacing) {
            HStack(spacing: Theme.rowMetaSpacing) {
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    let login = Text(comment.author?.login ?? "ghost").foregroundStyle(.primary).fontWeight(.semibold)
                    Text("\(login) commented \(comment.createdAt.formatted(.relative(presentation: .named)))")
                }
                .font(Theme.Fonts.pageMeta)
                .foregroundStyle(.secondary)
                if isNew(comment) { Badge("New", tint: .red) }
                Spacer(minLength: 0)
                ReactionButton(review.reactionSubject(comment))
            }
            CommentText(markdown: comment.body, baseURL: baseURL)
            ReactionBar(review.reactionSubject(comment))
        }
        .padding(Theme.cardPadding)
    }
}

/// A comment in the pending review, with its Edit and Delete buttons.
struct PendingComment: View {
    let draft: DraftComment
    let review: ReviewModel
    let baseURL: URL?
    /// False for an outdated draft, because the editor opens on the comment's line and that line is no longer in the diff.
    var canEdit = true
    @State private var isConfirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.rowMetaSpacing) {
            HStack(spacing: Theme.rowGlyphSpacing) {
                Text("You").font(Theme.Fonts.pageMeta.weight(.semibold))
                Badge("Pending", systemImage: "clock", tint: .orange)
                Spacer(minLength: 0)
                if canEdit {
                    Button("Edit Comment", systemImage: "pencil") { review.open(.edit(draft: draft.id)) }
                }
                Button("Delete Comment", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            CommentText(markdown: draft.body, baseURL: baseURL)
        }
        .padding(Theme.cardPadding)
        .confirmationDialog("Delete this pending comment?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Delete Comment", role: .destructive) { review.delete(draft.id) }
        } message: {
            Text("The comment has not been sent. Deleting it can't be undone.")
        }
    }
}
#endif
