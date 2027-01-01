import DiffKit
import Foundation
import GitHubKit
import SwiftUI
import Testing
@testable import DiffUI

private let sample = """
    diff --git a/docs/guide.md b/docs/guide.md
    index 1111111..2222222 100644
    --- a/docs/guide.md
    +++ b/docs/guide.md
    @@ -2,5 +2,6 @@
     two
     three
    -four
    +FOUR
    +four and a half
     five
     six

    """

private let lastVisit = Date(timeIntervalSince1970: 1_000)

private func comment(_ id: String, by login: String?, secondsAfterVisit: TimeInterval) -> GitHubKit.Comment {
    let author = login.map { User(login: $0, avatarURL: URL(string: "https://example.com/\($0).png")!, isBot: false) }
    return Comment(
        id: id, databaseID: 1, author: author, body: "A comment", createdAt: lastVisit.addingTimeInterval(secondsAfterVisit),
        reactions: []
    )
}

private func thread(_ id: String, line: Int?, outdated: Bool = false, _ comments: [GitHubKit.Comment]) -> ReviewThread {
    ReviewThread(
        id: id, path: "docs/guide.md", line: line, startLine: nil, diffSide: .right, startDiffSide: nil,
        isResolved: false, isOutdated: outdated, comments: comments
    )
}

struct NewCommentTests {
    @Test func aCommentThatSomebodyElseAddedAfterTheLastVisitIsNew() {
        #expect(isNew(comment("c", by: "hubot", secondsAfterVisit: 1), since: lastVisit, viewer: "monalisa"))
        #expect(!isNew(comment("c", by: "hubot", secondsAfterVisit: -1), since: lastVisit, viewer: "monalisa"))
    }

    @Test func aDeletedUsersCommentCanBeNew() {
        #expect(isNew(comment("c", by: nil, secondsAfterVisit: 1), since: lastVisit, viewer: "monalisa"))
    }

    @Test func theViewersOwnCommentIsNeverNew() {
        #expect(!isNew(comment("c", by: "monalisa", secondsAfterVisit: 1), since: lastVisit, viewer: "monalisa"))
    }

    @Test func nothingIsNewOnAFirstVisit() {
        #expect(!isNew(comment("c", by: "hubot", secondsAfterVisit: 1), since: nil, viewer: "monalisa"))
    }
}

struct FileCommentTests {
    private let diff = Diff(parsing: sample)
    private var file: FileDiff.ID { diff.files[0].id }

    @Test func aFilesCommentsLeaveOutThreadsThatHaveNoLineInTheDiff() {
        let layout = ReviewLayout(
            diff: diff,
            threads: [
                thread("t1", line: 4, [comment("a", by: "hubot", secondsAfterVisit: 1), comment("b", by: "monalisa", secondsAfterVisit: 2)]),
                thread("t2", line: 6, [comment("c", by: "hubot", secondsAfterVisit: 3)]),
                thread("t3", line: nil, outdated: true, [comment("d", by: "hubot", secondsAfterVisit: 4)]),
            ],
            drafts: []
        )
        #expect(Set(layout.comments(in: file).map(\.id)) == ["a", "b", "c"])
        #expect(layout.comments(in: "another/file.md").isEmpty)
    }

    @Test func onlyALineWithAMatchingCommentIsReturned() {
        let layout = ReviewLayout(
            diff: diff,
            threads: [
                thread("t1", line: 4, [comment("old", by: "hubot", secondsAfterVisit: -5)]),
                thread("t2", line: 5, [comment("old too", by: "hubot", secondsAfterVisit: -4), comment("new", by: "hubot", secondsAfterVisit: 9)]),
            ],
            drafts: []
        )
        let lines = layout.lines(in: file) { isNew($0, since: lastVisit, viewer: "monalisa") }
        #expect(lines == [.addition(new: 5)])
    }

    @Test func aFilesDraftCountIncludesNewThreadsAndRepliesAndLeavesOutOutdatedDrafts() {
        func draft(line: Int, in path: String = "docs/guide.md") -> DraftComment {
            DraftComment(anchor: CommentAnchor(path: path, end: DiffPosition(side: .right, line: line)), body: "A draft")
        }
        let layout = ReviewLayout(
            diff: diff,
            threads: [thread("t1", line: 4, [comment("a", by: "hubot", secondsAfterVisit: 1)])],
            drafts: [
                draft(line: 5),
                DraftComment(target: .reply(threadID: "t1"), body: "A reply"),
                // Line 40 isn't in the diff, and the diff doesn't have the other file.
                draft(line: 40),
                draft(line: 5, in: "another/file.md"),
            ]
        )
        #expect(layout.draftCount(in: file) == 2)
        #expect(layout.draftCount(in: "another/file.md") == 0)
    }
}

struct RowHeightChangeTests {
    private let file = Diff(parsing: sample).files[0]

    private func row(_ line: DiffLine, color: Bool = false) -> DiffRow {
        var text = AttributedString(line.text)
        if color { text.foregroundColor = .red }
        return DiffRow(id: RowID(file: file.id, item: .line(line.numbers)), kind: .unified(LineCell(line: line, text: text)))
    }

    @Test func aRowKeepsItsHeightWhenOnlyItsColorsChange() {
        let line = file.hunks[0].lines[0]
        #expect(row(line).hasHeight(of: row(line, color: true)))
    }

    @Test func aRowWithDifferentTextCanHaveADifferentHeight() {
        let lines = file.hunks[0].lines
        #expect(!row(lines[0]).hasHeight(of: row(lines[1])))
    }

    @Test func aSplitRowKeepsItsHeightUntilTheLineOnEitherSideChanges() {
        let lines = file.hunks[0].lines
        func split(_ old: DiffLine?, _ new: DiffLine?, color: Bool = false) -> DiffRow {
            func cell(_ line: DiffLine?) -> LineCell? { line.flatMap { row($0, color: color).cells.first } }
            return DiffRow(id: RowID(file: file.id, item: .end), kind: .split(old: cell(old), new: cell(new)))
        }
        let pair = split(lines[2], lines[3])
        #expect(pair.hasHeight(of: split(lines[2], lines[3], color: true)))
        #expect(!pair.hasHeight(of: split(lines[1], lines[3])))
        #expect(!pair.hasHeight(of: split(lines[2], lines[4])))
        #expect(!pair.hasHeight(of: split(nil, lines[3])))
        // The code wraps at a different width in the unified layout.
        #expect(!split(nil, lines[3]).hasHeight(of: row(lines[3])))
    }
}

struct FileNameTests {
    @Test func aPathSplitsIntoItsNameAndDirectory() {
        #expect(nameAndDirectory(of: "Sources/DiffUI/DiffModel.swift") == ("DiffModel.swift", "Sources/DiffUI"))
    }

    @Test func aFileAtTheRepositorysRootHasNoDirectory() {
        let path = nameAndDirectory(of: "README.md")
        #expect(path.name == "README.md")
        #expect(path.directory == nil)
    }
}

struct NewFileLineTests {
    private let file = Diff(parsing: sample).files[0]

    /// Returns the diff's line for a line number in the new file. The whole-file page uses it to decide whether to
    /// draw the change bar and whether to allow a comment.
    private func line(_ number: Int) -> DiffLine? { file.line(at: DiffPosition(side: .right, line: number)) }

    @Test func anAddedOrChangedLineIsAnAddition() {
        #expect([4, 5].map { line($0)?.text } == ["FOUR", "four and a half"])
        #expect([4, 5].map { line($0)?.kind } == [.addition, .addition])
    }

    @Test func anUnchangedLineInAHunkIsContext() {
        #expect([2, 3, 6, 7].map { line($0)?.kind } == [.context, .context, .context, .context])
        #expect(line(6)?.text == "five")
    }

    @Test func aLineOutsideEveryHunkIsNotInTheDiff() {
        #expect(line(1) == nil)
        #expect(line(8) == nil)
    }
}
