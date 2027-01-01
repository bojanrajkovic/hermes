import DiffKit
import Foundation
import GitHubKit
import RepoKit
@testable import StateKit
import Testing
import TestSupport
@testable import DiffUI

/// A diff of three files. Each file has one hunk with three lines.
private let sample = ["a.md", "b.md", "c.md"].map { path in
    """
    diff --git a/\(path) b/\(path)
    --- a/\(path)
    +++ b/\(path)
    @@ -2,2 +2,3 @@
     two
    +two and a half
     three

    """
}.joined()

@MainActor
struct DiffScrollLayoutTests {
    private let files = Diff(parsing: sample).files.map { FileModel(diff: $0, layout: .unified) }

    /// The files' layout with 50-point headers and 20-point rows. An expanded file has four rows: the hunk's row and three lines.
    private func layout(of files: [FileModel]) -> DiffScrollLayout {
        let sections = diffSections(files: files, review: nil, writing: nil, isNew: { _ in false })
        return DiffScrollLayout(sections: sections, headerHeight: 50, rowHeights: sections.map { $0.rows.map { _ in 20 } })
    }

    private func place(_ section: Int, _ row: Int? = nil) -> DiffScrollLayout.Place { .init(section: section, row: row) }

    @Test func aCollapsedFileHasOnlyItsHeader() {
        files[1].isCollapsed = true
        let layout = layout(of: files)
        #expect(layout.sections.map(\.rows.count) == [4, 0, 4])
        #expect(layout.top(of: place(1)) == 130)
        #expect(layout.top(of: place(2)) == 180)
        #expect(layout.height == 310)
    }

    @Test func aHeaderSticksUntilItsFileEnds() {
        let layout = layout(of: files)
        #expect(layout.shownHeaderTop(ofSection: 1, visibleTop: 0) == 130)
        #expect(layout.shownHeaderTop(ofSection: 1, visibleTop: 170) == 170)
        // The end of the file at 260 pushes the header off.
        #expect(layout.shownHeaderTop(ofSection: 1, visibleTop: 250) == 210)
    }

    @Test func aSearchFindsWhatIsBetweenTwoPositions() {
        let layout = layout(of: files)
        #expect(layout.sections(from: 0, to: 130) == 0..<1)
        #expect(layout.sections(from: 129, to: 131) == 0..<2)
        #expect(layout.sections(from: -200, to: -100).isEmpty)
        #expect(layout.sections(from: 390, to: 500).isEmpty)
        #expect(layout.rows(ofSection: 1, from: 200, to: 230) == 1..<3)
        #expect(DiffScrollLayout().sections(from: 0, to: 100).isEmpty)
    }

    @Test func theTopPlaceIsTheFirstRowBelowTheStuckHeader() {
        let layout = layout(of: files)
        #expect(layout.topPlace(visibleTop: -30) == place(0))
        #expect(layout.topPlace(visibleTop: 0) == place(0))
        #expect(layout.topPlace(visibleTop: 10) == place(0, 0))
        #expect(layout.topPlace(visibleTop: 45) == place(0, 2))
        // The stuck header covers what is left of the first file.
        #expect(layout.topPlace(visibleTop: 100) == place(1))
        #expect(DiffScrollLayout().topPlace(visibleTop: 0) == nil)
    }

    // MARK: Loading files

    @Test func theFilesNearTheScreenLoadOnlyWhenTheScrollIsSlow() {
        files[1].isCollapsed = true
        let layout = layout(of: files)
        // The first file ends at 130, and the last one starts at 180.
        #expect(layout.filesToLoad(visibleTop: 0, height: 60, scrolled: 0, in: 0.1) == ["a.md"])
        #expect(layout.filesToLoad(visibleTop: 100, height: 60, scrolled: 6, in: 0.1) == ["a.md", "c.md"])
        #expect(layout.filesToLoad(visibleTop: 100, height: 60, scrolled: -7, in: 0.1) == nil)
    }

    // MARK: Scrolling to a row

    @Test func aRowScrollsToJustUnderItsHeaderOrToTheMiddle() {
        let layout = layout(of: files)
        let row = files[1].rows[2].id
        #expect(layout.visibleTop(showing: row, at: .top, visibleHeight: 250) == 170)
        // Of 250 points, the header takes 50 and the row 20, so 90 are above the row and 90 below.
        #expect(layout.visibleTop(showing: row, at: .center, visibleHeight: 250) == 80)
        #expect(layout.visibleTop(showing: RowID(file: "b.md", item: .header), at: .top, visibleHeight: 250) == 130)
    }

    @Test func aRowThatIsNotShownScrollsToItsFilesHeader() {
        let row = files[1].rows[2].id
        files[1].isCollapsed = true
        let layout = layout(of: files)
        #expect(layout.visibleTop(showing: row, at: .center, visibleHeight: 250) == 130)
        #expect(layout.visibleTop(showing: RowID(file: "gone.md", item: .header), at: .top, visibleHeight: 250) == nil)
    }

    // MARK: Keeping the place

    @Test func collapsingTheFileAtTheTopLeavesItsHeaderAtTheTop() {
        let before = layout(of: files)
        files[1].setViewed(true)
        #expect(before.visibleTop(keeping: 170, in: layout(of: files)) == 130)
    }

    @Test func collapsingAFileFurtherDownKeepsTheScrollPosition() {
        let before = layout(of: files)
        files[1].setViewed(true)
        #expect(before.visibleTop(keeping: 40, in: layout(of: files)) == 40)
    }

    @Test func collapsingAFileAboveMovesTheScrollByTheRowsThatWentAway() {
        let before = layout(of: files)
        files[0].setViewed(true)
        #expect(before.visibleTop(keeping: 170, in: layout(of: files)) == 90)
    }

    @Test func expandingAFileOpensItUnderItsHeader() {
        files[1].isCollapsed = true
        let before = layout(of: files)
        files[1].isCollapsed = false
        #expect(before.visibleTop(keeping: 130, in: layout(of: files)) == 130)
        // The end of the collapsed file has pushed part of its header off.
        #expect(before.visibleTop(keeping: 140, in: layout(of: files)) == 140)
    }

    @Test func linesShownInPlaceOfTheTopRowStartUnderTheHeader() {
        let file = files[1]
        file.apply(regions: file.diff.hiddenRegions(newText: "one\ntwo\ntwo and a half\nthree\nfour\n"), for: file.diff)
        let before = layout(of: files)
        // The hunk's row is under the header. Showing the hidden line removes the hunk's row.
        #expect(before.topPlace(visibleTop: 135) == place(1, 0))
        file.expand(region: 0, .all)
        #expect(!file.rows.contains { if case .hunk(let header) = $0.kind { header.region == 0 } else { false } })
        // The first line that it hid is whole under the header.
        #expect(before.visibleTop(keeping: 135, in: layout(of: files)) == 130)
    }

    @Test func aPushThatAddsLinesAboveTheTopRowKeepsTheRowInPlace() {
        let before = layout(of: files)
        // "+two and a half" is under the header.
        #expect(before.topPlace(visibleTop: 170) == place(1, 2))
        let pushed = sample.replacingOccurrences(of: "+++ b/b.md\n@@ -2,2 +2,3 @@\n two\n", with: """
        +++ b/b.md
        @@ -2,2 +2,5 @@
         two
        +two and a quarter
        +two and a third

        """)
        files[1].replace(Diff(parsing: pushed).files[1])
        #expect(before.visibleTop(keeping: 170, in: layout(of: files)) == 210)
    }

    @Test func aDeletedLineKeepsItsPlaceWhenTheLayoutPairsItWithAnAddedLine() {
        // Ten lines replace ten others, so the unified layout has 21 rows and the split layout has 11.
        func lines(_ marker: String) -> String { (1...10).map { "\(marker)\(marker)\($0)\n" }.joined() }
        let diff = Diff(parsing: "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1,10 +1,10 @@\n" + lines("-") + lines("+"))
        let file = FileModel(diff: diff.files[0], layout: .unified)
        let before = layout(of: [file])
        // Deleted line 8 is under the header.
        #expect(before.topPlace(visibleTop: 160) == place(0, 8))
        file.layout = .split
        let after = layout(of: [file])
        #expect(before.visibleTop(keeping: 160, in: after) == 160)
        #expect(after.place(of: before.id(of: place(0, 8))) == place(0, 8))
        // Added line 8 moves up ten rows, because the deleted lines no longer have rows of their own.
        #expect(before.visibleTop(keeping: 360, in: after) == 160)
    }

    @Test func aRepeatedRowMatchesOnlyNextToAMatchedRow() {
        // The "}" at 0 in the new rows is a new line, so no old row matches it.
        #expect(matchingRows(from: ["a", "}", "b", "}"], to: ["}", "x", "a", "}", "c", "b", "}"]) == [0: 2, 1: 3, 2: 5, 3: 6])
        // The new rows leave out "b" and the "}" after it, so neither one has a match.
        #expect(matchingRows(from: ["a", "b", "}", "c", "}"], to: ["a", "c", "}"]) == [0: 0, 3: 1, 4: 2])
        #expect(matchingRows(from: ["}", "}"], to: ["}", "}"]) == [:])
    }

    @Test func whenAFileLeavesTheDiffTheFileAboveKeepsItsPlace() {
        let before = layout(of: files)
        let after = layout(of: [files[0], files[2]])
        // The last row of the first file stays where it was, above the screen.
        #expect(before.visibleTop(keeping: 170, in: after) == 170)
        #expect(before.visibleTop(keeping: 300, in: after) == 170)
    }
}

struct ViewedSummaryTests {
    @Test func theLineHasTheViewedCountAndTheLineCounts() {
        #expect(viewedSummary(viewed: 2, of: 35, additions: 235, deletions: 62) == "2 of 35 viewed · +235 −62")
    }
}

/// The parts of `DiffModel` that work differently for the iOS list.
@MainActor
struct ListThatKeepsItsPlaceTests {
    private let pullRequest = PullRequest(
        id: "PR", number: 7, title: "Guide", url: URL(string: "https://github.com/acme/app/pull/7")!,
        repository: RepositoryRef(owner: "acme", name: "app"), author: nil, isDraft: false, createdAt: .now, updatedAt: .now,
        headRefName: "guide", baseRefName: "main", headOID: "abc", reviewDecision: nil, additions: 3, deletions: 0,
        changedFileCount: 3, mergeable: .mergeable, labels: [], checkState: nil, stack: nil, closingIssues: []
    )

    private func model(files: [String: String] = [:], sample: String = sample, store: GitHubStore? = nil) async -> DiffModel {
        let model = DiffModel(
            source: .pullRequest(pullRequest), store: store, client: GitHubClient(token: { "" }), repoCache: RepoCache(root: URL(filePath: "/nonexistent")),
            draftsRoot: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        )
        model.headTree = { _ in MemoryTree(files: files) }
        model.listKeepsPlace = true
        await model.showInvented(text: sample)
        await model.background?.value
        return model
    }

    @Test func aFilesColorsAndHiddenLinesLoadOnlyWhenAskedFor() async {
        let text = "one\ntwo\ntwo and a half\nthree\nfour\n"
        let model = await model(files: ["a.md": text, "b.md": text])
        #expect(!model.files.contains { $0.isStyled || $0.hasRegions })

        await model.loadContents(of: model.files[1])
        #expect(model.files.map(\.isStyled) == [false, true, false])
        #expect(model.files.map(\.hasRegions) == [false, true, false])
    }

    @Test func aLargeDiffGetsItsColorsWhenTheUserLoadsIt() async throws {
        let lines = (0...largeFileLineLimit).map { "+let line\($0) = 0" }.joined(separator: "\n")
        let model = await model(sample: """
        diff --git a/big.swift b/big.swift
        new file mode 100644
        --- /dev/null
        +++ b/big.swift
        @@ -0,0 +1,\(largeFileLineLimit + 1) @@
        \(lines)

        """)
        let file = model.files[0]
        await model.loadContents(of: file)
        #expect(!file.isStyled)

        model.showLargeDiff(file)
        while !file.isStyled { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aLinkScrollsToItsLineOrElseToItsFile() async {
        let model = await model()
        let file = model.files[1]
        file.isCollapsed = true
        func open(line: Int) {
            model.pendingTarget = .file(pathHash: DeepLink.pathHash("b.md"), lines: DeepLink.Lines(side: .right, start: line, end: line))
        }
        open(line: 3)
        #expect(!file.isCollapsed)
        #expect(model.scroll.request?.row == file.rows[2].id)
        // The diff leaves out line 900.
        open(line: 900)
        #expect(model.scroll.request?.row == RowID(file: file.id, item: .header))
        #expect(model.pendingTarget == nil)

        // When a link opens the changed files, the app sets the target before the diff loads.
        let unloaded = DiffModel(
            source: .pullRequest(pullRequest), client: GitHubClient(token: { "" }), repoCache: RepoCache(root: URL(filePath: "/nonexistent")),
            draftsRoot: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        )
        unloaded.listKeepsPlace = true
        unloaded.pendingTarget = .file(pathHash: DeepLink.pathHash("b.md"), lines: DeepLink.Lines(side: .right, start: 3, end: 3))
        #expect(unloaded.scroll.request == nil)
        await unloaded.showInvented(text: sample)
        #expect(unloaded.scroll.request?.row == file.rows[2].id)
    }

    @Test func aLinkToACommentScrollsToItsThreadsCardAndOpensIt() async throws {
        let store = GitHubStore(client: GitHubClient(token: { "" }))
        let thread = ReviewThread(
            id: "t", path: "b.md", line: 3, startLine: nil, diffSide: .right, startDiffSide: nil, isResolved: true, isOutdated: false,
            comments: [Comment(id: "c", databaseID: 42, author: nil, body: "note", createdAt: .now, reactions: [])]
        )
        store.details[pullRequest.key] = PullRequestDetail(
            id: "PR", body: "", reactions: [], comments: [], reviews: [], requestedReviewers: [], commits: [], reviewThreads: [thread]
        )
        let model = await model(store: store)
        let review = try #require(model.review)
        model.files[1].isCollapsed = true

        model.pendingTarget = .reviewComment(42)
        #expect(model.scroll.request?.row == RowID(file: "b.md", item: .thread("t")))
        #expect(!model.files[1].isCollapsed)
        #expect(review.expandedThreads == ["t"])
        // A link only scrolls. A focused line could open a sheet.
        #expect(review.focusedLine == nil)
    }

    @Test func aLinkToALineOfALargeFileLoadsTheFile() async {
        let lines = (0...largeFileLineLimit).map { "+let line\($0) = 0" }.joined(separator: "\n")
        let model = await model(sample: """
        diff --git a/big.swift b/big.swift
        new file mode 100644
        --- /dev/null
        +++ b/big.swift
        @@ -0,0 +1,\(largeFileLineLimit + 1) @@
        \(lines)

        """)
        #expect(model.files[0].isHeldBack)
        model.pendingTarget = .file(pathHash: DeepLink.pathHash("big.swift"), lines: DeepLink.Lines(side: .right, start: 9, end: 9))
        #expect(model.files[0].rows.contains { $0.id == RowID(file: model.files[0].id, item: .line(.addition(new: 9))) })
    }

    @Test func aFileThatCannotBeReadStillGetsItsColors() async {
        let model = await model()
        await model.loadContents(of: model.files[0])
        #expect(model.files[0].isStyled && model.files[0].wantsRegions)
    }

    @Test(.timeLimit(.minutes(1))) func aDiffThatIsShownAgainLoadsAgainOnlyForANewHeadCommit() async throws {
        let stub = StubHTTP()
        let store = GitHubStore(client: stub.client)
        let model = DiffModel(
            source: .pullRequest(pullRequest), store: store, client: stub.client,
            repoCache: RepoCache(root: URL(filePath: "/nonexistent")),
            draftsRoot: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        )
        model.headTree = { _ in MemoryTree(files: [:]) }
        func answer(head: String, diff: String) {
            stub.enqueue("""
            {"repository":{"pullRequest":{"headRefOid":"\(head)","updatedAt":"2026-01-01T00:00:00Z",
            "files":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[]}}}}
            """)
            stub.enqueue(body: diff)
        }

        answer(head: "abc", diff: sample)
        let first = Task { await model.run() }
        while model.phase != .loaded || store.revisions[pullRequest.key] == nil { try await Task.sleep(for: .milliseconds(5)) }
        first.cancel()
        await first.value

        // A load would show this diff, which has one file.
        answer(head: "def", diff: String(sample.prefix(sample.count / 3)))
        let second = Task { await model.run() }
        defer { second.cancel() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.files.count == 3)

        store.take(PullRequestRevision(headOID: "def", updatedAt: .now, viewedPaths: []), for: pullRequest.key, startedAt: .now)
        while model.files.count == 3 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.refreshError == nil)
    }

    @Test func markingAFileViewedCollapsesItWithoutAScrollRequest() async {
        let model = await model()
        model.visibleRowsChanged([model.files[0].rows[1].id])
        model.setViewed(true, for: model.files[0])
        #expect(model.files[0].isCollapsed)
        #expect(model.scroll.request == nil)
    }
}
