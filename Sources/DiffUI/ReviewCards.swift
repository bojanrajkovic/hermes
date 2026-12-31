import DiffKit
import Foundation
import GitHubKit

/// A review thread or a pending comment that the iOS app shows as a card under its line.
enum ReviewCard: Identifiable, Hashable, Sendable {
    case thread(ReviewThread, isCollapsed: Bool)
    /// A pending comment that starts a new thread. A pending reply is part of its thread's card.
    case draft(DraftComment)

    /// The ID of the card's row in the diff.
    var id: RowID.Item {
        switch self {
        case .thread(let thread, _): .thread(thread.id)
        case .draft(let draft): .draft(draft.id)
        }
    }

    /// Returns whether this card is about as tall as `other`. Expanding or collapsing a thread changes the
    /// card's height, so it returns false. After any other change it returns true, because the old height is a
    /// good estimate until the card is measured again.
    func hasHeight(of other: ReviewCard) -> Bool {
        if case .thread(_, let isCollapsed) = self, case .thread(_, let wasCollapsed) = other { return isCollapsed == wasCollapsed }
        return true
    }
}

extension ReviewLayout {
    /// Returns whether a thread's card shows only its header. A resolved thread is collapsed until the user
    /// expands it or it has a pending reply.
    func isCollapsed(_ thread: ReviewThread, expanded: Set<ReviewThread.ID>) -> Bool {
        thread.isResolved && !expanded.contains(thread.id) && replies[thread.id] == nil
    }

    /// Returns the cards of each commented line of a file: the line's threads, then its pending comments.
    ///
    /// - Parameter expanded: The resolved threads that the user has expanded.
    func cards(in file: FileDiff.ID, expanded: Set<ReviewThread.ID>) -> [DiffLine.Numbers: [ReviewCard]] {
        (lines[file] ?? [:]).mapValues { items in
            items.threads.map { .thread($0, isCollapsed: isCollapsed($0, expanded: expanded)) } + items.drafts.map(ReviewCard.draft)
        }
    }

    /// Returns the cards on the deleted lines of a file, in the diff's order. A whole-file page shows only
    /// the new version, which doesn't have those lines.
    func cardsOnDeletedLines(of file: FileDiff) -> [ReviewCard] {
        let cards = cards(in: file.id, expanded: [])
        return file.hunks.flatMap(\.lines).filter { $0.kind == .deletion }.flatMap { cards[$0.numbers] ?? [] }
    }
}

/// Stores the measured heights of review cards and their comments, and estimates the heights that haven't
/// been measured. A comment renders in a web view, so its height is unknown until the render finishes.
@MainActor
final class CardHeights {
    enum Item: Hashable {
        case thread(ReviewThread.ID, isCollapsed: Bool)
        case draft(DraftComment.ID)
        /// A comment's Markdown.
        case text(String)
    }

    /// The card width and text size that a height was measured at.
    struct Space: Hashable {
        /// The width of the card.
        let width: CGFloat
        /// The system's text size, as the point size of the body font.
        let textSize: CGFloat
    }

    private struct Key: Hashable {
        let item: Item
        let space: Space
    }

    private var heights: [Key: CGFloat] = [:]

    subscript(item: Item, space: Space) -> CGFloat? {
        get { heights[Key(item: item, space: space)] }
        set { heights[Key(item: item, space: space)] = newValue }
    }

    /// Returns the measured height of a comment's text. If the text hasn't been measured, estimates the height
    /// from the text's length.
    func height(ofText markdown: String, in space: Space) -> CGFloat {
        if let height = self[.text(markdown), space] { return height }
        // The page's font has a fixed size of 14 points, and a line height of 21.
        let columns = max((space.width - 2 * Self.padding) / 7, 1)
        return markdown.split(whereSeparator: \.isNewline).reduce(0) { $0 + max((CGFloat($1.count) / columns).rounded(.up), 1) * 21 }
    }

    /// Returns the measured height of a card, or an estimate if the card hasn't been measured.
    ///
    /// - Parameter replies: The pending replies to the card's thread.
    func height(of card: ReviewCard, replies: [DraftComment], in space: Space) -> CGFloat {
        if let height = self[Item(card), space] { return height }
        // The height of a line of text with its padding. An author line, a header, and the Reply button are
        // each about this tall.
        let line = space.textSize * 1.3 + 2 * Self.padding
        switch card {
        case .thread(_, isCollapsed: true):
            return line
        case .thread(let thread, _):
            return (thread.comments.map(\.body) + replies.map(\.body)).reduce(line) { $0 + line + height(ofText: $1, in: space) }
        case .draft(let draft):
            return line + height(ofText: draft.body, in: space)
        }
    }

    private static let padding: CGFloat = 12
}

extension CardHeights.Item {
    init(_ card: ReviewCard) {
        switch card {
        case .thread(let thread, let isCollapsed): self = .thread(thread.id, isCollapsed: isCollapsed)
        case .draft(let draft): self = .draft(draft.id)
        }
    }
}
