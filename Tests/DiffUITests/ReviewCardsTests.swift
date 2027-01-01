import DiffKit
import Foundation
import GitHubKit
@testable import MarkdownUI
import Testing
@testable import DiffUI

/// Two files. The first one changes its middle line from "four" to "FOUR".
private let sample = """
    diff --git a/guide.md b/guide.md
    --- a/guide.md
    +++ b/guide.md
    @@ -3,3 +3,3 @@
     three
    -four
    +FOUR
     five
    diff --git a/next.md b/next.md
    --- a/next.md
    +++ b/next.md
    @@ -1,1 +1,2 @@
     one
    +two

    """

private func thread(_ id: String, line: Int, side: GitHubKit.DiffSide = .right, resolved: Bool = false, body: String = "") -> ReviewThread {
    ReviewThread(
        id: id, path: "guide.md", line: line, startLine: nil, diffSide: side, startDiffSide: nil, isResolved: resolved, isOutdated: false,
        comments: [Comment(id: "\(id)-1", databaseID: 1, author: nil, body: body, createdAt: .now, reactions: [])]
    )
}

private func draft(_ line: Int, side: DiffKit.DiffSide = .right) -> DraftComment {
    DraftComment(anchor: CommentAnchor(path: "guide.md", end: DiffPosition(side: side, line: line)), body: "note")
}

private func reply(to thread: String) -> DraftComment { DraftComment(target: .reply(threadID: thread), body: "reply") }

@MainActor
struct ReviewCardsTests {
    private let diff = Diff(parsing: sample)
    private var file: FileDiff { diff.files[0] }

    private func layout(_ threads: [ReviewThread], _ drafts: [DraftComment] = []) -> ReviewLayout {
        ReviewLayout(diff: diff, threads: threads, drafts: drafts)
    }

    @Test func threadCardsThenPendingCommentCardsFollowTheirLine() {
        let files = diff.files.map { FileModel(diff: $0, layout: .unified) }
        let pending = draft(4)
        let review = layout([thread("t1", line: 4), thread("t2", line: 4), thread("t3", line: 4, side: .left)], [pending])
        func items() -> [RowID.Item] {
            diffSections(files: files, review: review, writing: nil, isNew: { _ in false })[0].rows.map(\.id.item)
        }
        let lines = files[0].rows.map(\.id.item)
        #expect(items() == lines[...2] + [.thread("t3"), lines[3], .thread("t1"), .thread("t2"), .draft(pending.id), lines[4]])

        files[0].isCollapsed = true
        #expect(items().isEmpty)
    }

    @Test func cardsFollowTheirSplitRowAndTheDeletedLinesCardsComeFirst() {
        let files = diff.files.map { FileModel(diff: $0, layout: .split) }
        let pending = draft(4, side: .left)
        let review = layout([thread("new", line: 4), thread("old", line: 4, side: .left), thread("same", line: 5)], [pending])
        let section = diffSections(files: files, review: review, writing: nil, isNew: { _ in false })[0]
        let cards = section.rows.map { row -> (id: RowID.Item, side: DiffKit.DiffSide)? in
            if case .card(let card, let side) = row.kind { (card.id, side) } else { nil }
        }
        // The rows are the hunk's row, line 3, the split row for old and new line 4, its three cards, line 5, and its card.
        #expect(cards.map { $0?.id } == [nil, nil, nil, .thread("old"), .draft(pending.id), .thread("new"), nil, .thread("same")])
        #expect(cards.map { $0?.side } == [nil, nil, nil, .left, .left, .right, nil, .right])

        // Each line of the pair has its own badge, and an unchanged line has its badge on the new side.
        #expect(section.badges(of: section.rows[2]).mapValues(\.count) == [.left: 2, .right: 1])
        #expect(section.badges(of: section.rows[6]).mapValues(\.count) == [.right: 1])
    }

    @Test func onlyAResolvedThreadCollapsesAndAPendingReplyKeepsItOpen() {
        let resolved = thread("r", line: 4, resolved: true)
        let review = layout([resolved, thread("t", line: 5)])
        #expect(review.isCollapsed(resolved, expanded: []))
        #expect(!review.isCollapsed(resolved, expanded: ["r"]))
        #expect(!review.isCollapsed(thread("t", line: 5), expanded: []))
        #expect(!layout([resolved], [reply(to: "r")]).isCollapsed(resolved, expanded: []))
    }

    @Test func theCardsOnDeletedLinesAreInTheDiffsOrder() {
        let pending = draft(4, side: .left)
        let cards = layout([thread("t1", line: 4), thread("t2", line: 4, side: .left)], [pending]).cardsOnDeletedLines(of: file)
        #expect(cards.map(\.id) == [.thread("t2"), .draft(pending.id)])
        #expect(layout([thread("t1", line: 4)]).cardsOnDeletedLines(of: file).isEmpty)
    }

    // MARK: Heights

    private let space = CardHeights.Space(width: 300, textSize: 17)

    @Test func aMeasuredHeightAppliesOnlyToItsWidthTextSizeAndCollapseState() {
        let heights = CardHeights()
        let card = ReviewCard.thread(thread("t", line: 4, resolved: true), isCollapsed: false)
        heights[CardHeights.Item(card), space] = 240
        #expect(heights.height(of: card, replies: [], in: space) == 240)
        #expect(heights.height(of: card, replies: [], in: .init(width: 500, textSize: 17)) != 240)
        #expect(heights.height(of: card, replies: [], in: .init(width: 300, textSize: 23)) != 240)
        #expect(heights.height(of: .thread(thread("t", line: 4, resolved: true), isCollapsed: true), replies: [], in: space) != 240)
    }

    @Test func anEstimateGrowsWithTheTextAndUsesTheTextsMeasuredHeight() {
        let heights = CardHeights()
        func height(_ body: String, replies: [DraftComment] = []) -> CGFloat {
            heights.height(of: .thread(thread("t", line: 4, body: body), isCollapsed: false), replies: replies, in: space)
        }
        let long = String(repeating: "word ", count: 100)
        #expect(height("one\ntwo\nthree") > height("one"))
        #expect(height(long) > height("one"))
        #expect(height("one", replies: [reply(to: "t")]) > height("one"))

        let estimate = height(long), text = heights.texts.height(of: long, width: space.textWidth)
        heights.texts[long, width: space.textWidth] = text + 50
        #expect(height(long) == estimate + 50)
    }

    @Test func nearbyOffscreenCardsArePreparedNearestFirst() {
        let files = diff.files.map { FileModel(diff: $0, layout: .unified) }
        let sections = diffSections(files: files, review: layout([thread("a", line: 3), thread("b", line: 5)]), writing: nil) { _ in false }
        let heights = sections.map { $0.rows.map { row -> CGFloat in if case .card = row.kind { 40 } else { 20 } } }
        // Card "a" extends from 90 to 130, and card "b" extends from 190 to 230.
        let rows = DiffScrollLayout(sections: sections, headerHeight: 50, rowHeights: heights)
        func prepared(at visibleTop: CGFloat) -> [RowID.Item] {
            rows.cardsToPrepare(visibleTop: visibleTop, height: 30).map { rows.id(of: $0).item }
        }
        #expect(prepared(at: 140) == [.thread("a"), .thread("b")])
        #expect(prepared(at: 150) == [.thread("b"), .thread("a")])
        // Card "a" is on the screen, and card "b" is more than two screen heights below it.
        #expect(prepared(at: 90) == [])
        #expect(prepared(at: 101) == [.thread("b")])
        // Card "a" is one screen height above the screen, and card "b" starts at the screen's bottom.
        #expect(prepared(at: 160) == [.thread("b")])
    }

    // MARK: Keeping the place

    private let card = ReviewCard.thread(thread("t", line: 4, resolved: true), isCollapsed: false)

    /// Returns the layout of the two files with 50-point headers and 20-point lines, and with `card` under the
    /// first file's fourth row. The card's top is at 130 and its bottom is at `130 + height`.
    private func scroll(cardHeight height: CGFloat, isCollapsed: Bool = false) -> DiffScrollLayout {
        let files = diff.files.map { FileModel(diff: $0, layout: .unified) }
        let sections = diffSections(files: files, review: layout([thread("t", line: 4, resolved: true)]), expanded: isCollapsed ? [] : ["t"], writing: nil) { _ in false }
        let heights = sections.map { $0.rows.map { row -> CGFloat in if case .card = row.kind { height } else { 20 } } }
        return DiffScrollLayout(sections: sections, headerHeight: 50, rowHeights: heights)
    }

    @Test func resizingCardsMovesOnlyWhatIsBelowThem() throws {
        let before = scroll(cardHeight: 100)
        #expect(before.resizingCards { _, _, _ in 100 } == nil)
        let after = try #require(before.resizingCards { _, _, _ in 160 })
        #expect(after.rowHeights(ofSection: 0) == [20, 20, 20, 20, 160, 20])
        #expect(after.height == before.height + 60)
    }

    @Test func aCardThatGrowsAboveTheTopRowMovesTheScroll() {
        let (before, after) = (scroll(cardHeight: 100), scroll(cardHeight: 160))
        // At 185, the line after the card is under the stuck header. At 260, the second file's first line is under it.
        #expect(before.visibleTop(keeping: 185, in: after) == 245)
        #expect(before.visibleTop(keeping: 260, in: after) == 320)
    }

    @Test func aCardThatGrowsBelowTheTopRowDoesNotMoveTheScroll() {
        #expect(scroll(cardHeight: 100).visibleTop(keeping: 40, in: scroll(cardHeight: 160)) == 40)
    }

    @Test func aCardAtTheTopKeepsItsBottomInPlaceWhenItGrows() {
        let (before, after) = (scroll(cardHeight: 100), scroll(cardHeight: 160))
        // The stuck header covers the card's top 40 points.
        #expect(before.visibleTop(keeping: 120, in: after) == 180)
        // The card's top is just under the header, so the card grows down.
        #expect(before.visibleTop(keeping: 80, in: after) == 80)
    }

    @Test func aCardThatTheUserOpensKeepsItsHeaderInPlace() {
        #expect(scroll(cardHeight: 44, isCollapsed: true).visibleTop(keeping: 85, in: scroll(cardHeight: 160)) == 85)
    }
}
