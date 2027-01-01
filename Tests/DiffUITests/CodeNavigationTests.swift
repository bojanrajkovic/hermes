import DiffKit
import Foundation
import GitHubKit
import os
import RepoKit
import SyntaxKit
import Testing
@testable import DiffUI

private let sample = """
    diff --git a/Sources/Cart.swift b/Sources/Cart.swift
    index 1111111..2222222 100644
    --- a/Sources/Cart.swift
    +++ b/Sources/Cart.swift
    @@ -3,4 +3,5 @@ struct Cart {
         var items: [Item] = []
     
    -    func total() -> Int { 0 }
    +    func total() -> Int {
    +\t\treturn items.reduce(0) { $0 + price(of: $1) }
         }
    @@ -40,2 +41,2 @@ struct Cart {
    -    let tax = 1
    +    let tax = rate(for: region)
     }
    diff --git a/Sources/Old.swift b/Sources/Old.swift
    deleted file mode 100644
    index 1111111..0000000
    --- a/Sources/Old.swift
    +++ /dev/null
    @@ -1 +0,0 @@
    -func price() {}

    """

/// Writes `files` under a scratch directory, as an unpacked archive has them, and returns a
/// tree over the directory.
private func directoryTree(_ files: [String: String]) throws -> (tree: DirectoryTree, root: URL) {
    let root = FileManager.default.temporaryDirectory.appending(path: "hermes-navigation-\(UUID().uuidString)")
    for (path, text) in files {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    return (DirectoryTree(directory: root), root)
}

struct ShownLinesTests {
    @Test func theDiffsLinesKeepTheirLineNumbers() {
        let tree = shownLinesTree(of: Diff(parsing: sample).files)

        let lines = (tree.files["Sources/Cart.swift"] ?? "").components(separatedBy: "\n")
        #expect(lines.count == 42)
        #expect(lines[2] == "    var items: [Item] = []")
        #expect(lines[4] == "    func total() -> Int {")
        #expect(lines[7...39].allSatisfy { $0.isEmpty })
        #expect(lines[40] == "    let tax = rate(for: region)")
        #expect(tree.isPartial)
    }

    @Test func aDeletedFileHasNoLines() {
        #expect(shownLinesTree(of: Diff(parsing: sample).files).files.keys.sorted() == ["Sources/Cart.swift"])
    }

    @Test func aDefinitionThatTheDiffShowsIsFoundAtItsLine() async throws {
        let tree = shownLinesTree(of: Diff(parsing: sample).files)
        let found = try await DefinitionSearch.find(name: "total", origin: "Sources/Cart.swift", in: tree)
        #expect(found == .found([
            DefinitionLocation(path: "Sources/Cart.swift", line: 4, kind: .function, lineText: "    func total() -> Int {"),
        ]))
    }

    @Test @MainActor func aChangedFileThatCanBeReadIsSearchedWhole() async {
        let shown = MemoryTree(files: ["Sources/Cart.swift": "\n\nlet tax = 1", "Sources/New.swift": "let a = 1"], isPartial: true)
        let head = MemoryTree(files: ["Sources/Cart.swift": "struct Cart {\n}\nlet tax = 1\n", "Sources/Other.swift": "let b = 2\n"])

        let tree = await changedFilesTree(shown: shown, readingFrom: head)

        // The commit's tree can't read `New.swift`, so the result has only the diff's lines for it.
        // `Other.swift` isn't a changed file, so the search leaves it out.
        #expect(tree.files == ["Sources/Cart.swift": "struct Cart {\n}\nlet tax = 1\n", "Sources/New.swift": "let a = 1"])
        #expect(tree.isPartial)
    }
}

struct DirectoryTreeSearchTests {
    private static let files = [
        "Sources/Cart.swift": "struct Cart {\n    func total() -> Int { price(of: item) }\n}\n",
        "Sources/Pricing/Price.swift": "// price is cached\n\nfunc price(of item: Item) -> Int {\n    item.cents\n}\n",
        "Sources/Receipt.swift": "let line = price(of: first)\nlet note = \"price\"\n",
        "node_modules/pkg/price.js": "function price() {}\n",
        "README.md": "Call price to get a price.\n",
    ]

    @Test func aDefinitionOutsideTheChangedFilesIsFound() async throws {
        let (tree, root) = try directoryTree(Self.files)
        defer { try? FileManager.default.removeItem(at: root) }

        let found = try await DefinitionSearch.find(name: "price", origin: "Sources/Cart.swift", in: tree)

        #expect(found == .found([
            DefinitionLocation(path: "Sources/Pricing/Price.swift", line: 2, kind: .function, lineText: "func price(of item: Item) -> Int {"),
        ]))
    }

    @Test func referencesLeaveOutCommentsStringsAndVendoredFiles() async throws {
        let (tree, root) = try directoryTree(Self.files)
        defer { try? FileManager.default.removeItem(at: root) }

        let found = try await ReferenceSearch.find(name: "price", origin: "Sources/Cart.swift", in: tree)

        #expect(found.locations.map(\.id) == [
            "Sources/Cart.swift:1", "Sources/Receipt.swift:0", "Sources/Pricing/Price.swift:2", "README.md:0",
        ])
        #expect(!found.isTruncated)
    }
}

/// Lookups of a name that `web/card.ts` declares as a local, and that `web/total.ts` declares at its top level.
struct LocalDefinitionSearchTests {
    private static let diff = Diff(parsing: """
        diff --git a/web/card.ts b/web/card.ts
        index 1111111..2222222 100644
        --- a/web/card.ts
        +++ b/web/card.ts
        @@ -1,5 +1,5 @@
         function card(items: Item[]) {
        -  const total = sum(items);
        +  const count = items.length;
           log(items);
        -  return total;
        +  return count + total;
         }
        diff --git a/web/old.ts b/web/old.ts
        deleted file mode 100644
        index 1111111..0000000
        --- a/web/old.ts
        +++ /dev/null
        @@ -1,3 +0,0 @@
        -function old(total: number) {
        -  return total;
        -}

        """)
    private static let card = "function card(items: Item[]) {\n  const count = items.length;\n  log(items);\n  return count + total;\n}\n"
    private static let tree = MemoryTree(files: [
        "web/card.ts": card, "web/total.ts": "export const total = 1;\nexport const count = 2;\n",
    ])

    private func find(
        _ name: String, in path: String = "web/card.ts", at position: IdentifierPosition?
    ) async throws -> DefinitionSearch.Outcome {
        try await DefinitionSearch.find(name: name, origin: path, at: position, in: Self.tree)
    }

    @Test func aLocalComesBeforeATopLevelName() async throws {
        let found = try await find("count", at: IdentifierPosition(line: 3, column: 9))
        #expect(found == .local(
            DefinitionLocation(path: "web/card.ts", line: 1, kind: .variable, lineText: "  const count = items.length;"), source: Self.card
        ))
    }

    @Test func aLocalsReferencesAreOnlyInItsFile() async throws {
        let found = try await ReferenceSearch.find(
            name: "count", origin: "web/card.ts", at: IdentifierPosition(line: 3, column: 9), in: Self.tree)

        #expect(found.locations == [
            ReferenceLocation(path: "web/card.ts", line: 1, lineText: "  const count = items.length;"),
            ReferenceLocation(path: "web/card.ts", line: 3, lineText: "  return count + total;"),
        ])
        #expect(found.isFileOnly)
        #expect(!found.isTruncated)
    }

    @Test func aSearchForANameThatOnlyItsFileCanUseReadsOnlyThatFile() async throws {
        let tree = MemoryTree(files: [
            "web/a.ts": "const limit = 1;\nexport const twice = limit * 2;\n",
            "web/b.ts": "const limit = 5;\nexport const half = limit / 2;\n",
        ])

        let found = try await ReferenceSearch.find(name: "limit", origin: "web/a.ts", in: tree)

        #expect(found.locations.map(\.id) == ["web/a.ts:0", "web/a.ts:1"])
        #expect(found.isFileOnly)
    }

    @Test func aSearchForANameThatIsNotALocalCoversTheWholeTree() async throws {
        let withPosition = try await ReferenceSearch.find(
            name: "total", origin: "web/card.ts", at: IdentifierPosition(line: 3, column: 17), in: Self.tree)
        let withoutPosition = try await ReferenceSearch.find(name: "count", origin: "web/card.ts", in: Self.tree)

        #expect(withPosition.locations.map(\.id) == ["web/card.ts:3", "web/total.ts:0"])
        #expect(withoutPosition.locations.map(\.id) == ["web/card.ts:1", "web/card.ts:3", "web/total.ts:1"])
        #expect(!withPosition.isFileOnly)
    }

    @Test func aSearchForALocalOnADeletedLineCoversTheWholeTree() async throws {
        let position = IdentifierPosition(on: .deletion(old: 2), column: 8, of: Self.diff.files[0])

        let found = try await ReferenceSearch.find(name: "total", origin: "web/card.ts", at: position, in: Self.tree)

        #expect(found.locations.map(\.id) == ["web/card.ts:3", "web/total.ts:0"])
        #expect(!found.isFileOnly)
    }

    @Test func aNameWithoutALocalDeclarationIsFoundInTheWholeTree() async throws {
        let topLevel = DefinitionSearch.Outcome.found([
            DefinitionLocation(path: "web/total.ts", line: 0, kind: .constant, lineText: "export const total = 1;")
        ])
        #expect(try await find("total", at: IdentifierPosition(line: 3, column: 17)) == topLevel)
        #expect(try await find("total", at: nil) == topLevel)
    }

    @Test func aNameOnADeletedLineIsLookedUpInTheOldVersion() async throws {
        let position = IdentifierPosition(on: .deletion(old: 4), column: 9, of: Self.diff.files[0])
        let found = try await find("total", at: position)
        #expect(found == .local(
            DefinitionLocation(path: "web/card.ts", line: 1, kind: .variable, lineText: "  const total = sum(items);"),
            source: "function card(items: Item[]) {\n  const total = sum(items);\n  log(items);\n  return total;\n}\n"
        ))
    }

    @Test func aNameInADeletedFileIsLookedUpInTheOldVersion() async throws {
        let position = IdentifierPosition(on: .deletion(old: 2), column: 9, of: Self.diff.files[1])
        let found = try await find("total", in: "web/old.ts", at: position)
        #expect(found == .local(
            DefinitionLocation(path: "web/old.ts", line: 0, kind: .parameter, lineText: "function old(total: number) {"),
            source: "function old(total: number) {\n  return total;\n}\n"
        ))
    }

    @Test func aPositionIsInTheOldVersionOnADeletedLineOrOnTheOldSideOfAnUnchangedLine() {
        let file = Self.diff.files[0]
        let oldSide = IdentifierPosition(on: .context(old: 3, new: 5), side: .left, column: 2, of: file)
        #expect(oldSide.line == 2)
        #expect(oldSide.oldVersion == file)
        let context = IdentifierPosition(on: .context(old: 3, new: 5), column: 2, of: file)
        #expect(context.line == 4)
        #expect(context.oldVersion == nil)
        #expect(IdentifierPosition(on: .addition(new: 2), column: 2, of: file).oldVersion == nil)
        let deletion = IdentifierPosition(on: .deletion(old: 2), column: 2, of: file)
        #expect(deletion.line == 1)
        #expect(deletion.oldVersion == file)
    }
}

@MainActor
struct DefinitionModelTests {
    private func settled(_ model: DefinitionModel) async throws -> DefinitionModel.Page {
        for _ in 0..<200 {
            if let page = model.current, case .searching = page.phase {} else { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        return try #require(model.current)
    }

    @Test func aSearchOfAPartialTreeIsMarkedPartialAndRunsAgainOverTheWholeTree() async throws {
        let diffLines = MemoryTree(files: ["Sources/Cart.swift": "\n    func total() -> Int { price(of: item) }"], isPartial: true)
        var whole = diffLines
        whole.files["Sources/Price.swift"] = "func price(of item: Item) -> Int { item.cents }"
        whole.isPartial = false
        var tree = diffLines
        let model = DefinitionModel(fetchStatus: "")
        model.tree = { tree }

        model.lookUp(name: "price", from: "Sources/Cart.swift")
        let partial = try await settled(model)
        #expect(partial.isPartial)
        guard case .message(let title, _) = partial.phase else { Issue.record("expected a message"); return }
        #expect(title == "No Definition Found")

        tree = whole
        model.searchAgain()
        let found = try await settled(model)
        #expect(model.pages.count == 1)
        #expect(!found.isPartial)
        #expect(found.kind == .function)
        guard case .file(let path, let line, _) = found.phase else { Issue.record("expected a file"); return }
        #expect(path == "Sources/Price.swift")
        #expect(line == 0)

        model.reset()
        #expect(model.pages.isEmpty)
        #expect(!model.isOpen)
    }

    @Test func aLocalOnADeletedLineShowsTheOldVersionAndIsNotPartial() async throws {
        let diff = Diff(parsing: sample).files[1]
        let model = DefinitionModel(fetchStatus: "")
        model.tree = { MemoryTree(files: [:], isPartial: true) }
        let old = Diff(parsing: """
            diff --git a/a.swift b/a.swift
            deleted file mode 100644
            index 1111111..0000000
            --- a/a.swift
            +++ /dev/null
            @@ -1,3 +0,0 @@
            -func price(of item: Int) -> Int {
            -    item + 1
            -}

            """).files[0]

        model.lookUp(name: "item", from: "a.swift", at: IdentifierPosition(on: .deletion(old: 2), column: 4, of: old))
        let page = try await settled(model)

        #expect(page.kind == .parameter)
        #expect(page.oldVersion == old)
        #expect(!page.isPartial)
        guard case .file(let path, let line, let file) = page.phase else { Issue.record("expected a file"); return }
        #expect(path == "a.swift")
        #expect(line == 0)
        #expect(file.lines.count == 3)

        // This lookup finds no local, so its page has no `oldVersion`, even though the identifier is on
        // a deleted line.
        model.lookUp(name: "price", from: "Sources/Old.swift", at: IdentifierPosition(on: .deletion(old: 1), column: 5, of: diff))
        #expect(try await settled(model).oldVersion == nil)
    }

    @Test func referencesOfAPartialTreeAreMarkedPartial() async throws {
        let model = DefinitionModel(fetchStatus: "")
        model.tree = { MemoryTree(files: ["a.swift": "total()"], isPartial: true) }

        model.lookUp(.references, name: "total", from: "a.swift")
        let page = try await settled(model)

        #expect(page.isPartial)
        #expect(page.lookup == .references)
        #expect(page.origin == "a.swift")
    }

    @Test func aLocalsReferencesInAPartialTreeAreNotPartial() async throws {
        let model = DefinitionModel(fetchStatus: "")
        model.tree = { MemoryTree(files: ["a.swift": "func f() {\n    let total = 1\n    print(total)\n}"], isPartial: true) }

        model.lookUp(.references, name: "total", from: "a.swift", at: IdentifierPosition(line: 2, column: 10))
        let page = try await settled(model)

        #expect(!page.isPartial)
        guard case .references(let locations, _) = page.phase else { Issue.record("expected references"); return }
        #expect(locations.map(\.line) == [1, 2])
    }
}

/// Tests that `CodeLayout` finds the identifier at a point on a code line. The Mac's table
/// cell and the iOS collection view cell both use `CodeLayout`.
@MainActor
struct CodeLayoutTests {
    private let metrics = DiffMetrics()
    private let line: DiffLine
    private let identifiers: [Identifier]

    init() throws {
        // The second added line of the sample starts with two tabs.
        line = try #require(Diff(parsing: sample).files[0].hunks[0].lines.first { $0.text.contains("reduce") })
        let text = line.text as NSString
        identifiers = ["items", "reduce", "price"].map { name in
            let range = text.range(of: name)
            return Identifier(name: name, range: range.location..<NSMaxRange(range))
        }
    }

    private func layout(width: CGFloat) -> CodeLayout {
        CodeLayout(LineRowPainter.codeString(LineStyler.plain(line), metrics: metrics), width: width, metrics: metrics)
    }

    /// Returns the middle of the character at a UTF-16 offset of the displayed text, on a visual line.
    private func point(column: Int, visualLine: Int = 0) -> CGPoint {
        CGPoint(x: (CGFloat(column) + 0.5) * metrics.characterWidth, y: (CGFloat(visualLine) + 0.5) * metrics.lineHeight)
    }

    private func name(at point: CGPoint, width: CGFloat = 2_000) -> String? {
        layout(width: width).identifier(at: point, in: line.text, among: identifiers)?.name
    }

    @Test func aPointOnAnIdentifierFindsIt() {
        // Each tab shows as four spaces, so "return" starts at column 8 and "items" at column 15.
        let displayed = displayedText(line.text) as NSString
        #expect(name(at: point(column: displayed.range(of: "items").location)) == "items")
        #expect(name(at: point(column: displayed.range(of: "reduce").location + 5)) == "reduce")
        #expect(name(at: point(column: displayed.range(of: "price").location + 2)) == "price")
    }

    @Test func aPointOffEveryIdentifierFindsNone() {
        let displayed = displayedText(line.text) as NSString
        // The points are in the indentation, on a keyword, on punctuation, past the end of the line, and under the line.
        #expect(name(at: point(column: 2)) == nil)
        #expect(name(at: point(column: displayed.range(of: "return").location + 1)) == nil)
        #expect(name(at: point(column: displayed.range(of: "{").location)) == nil)
        #expect(name(at: point(column: displayed.length + 3)) == nil)
        #expect(name(at: point(column: displayed.range(of: "items").location, visualLine: 1)) == nil)
    }

    @Test func aPointOnAWrappedLineFindsTheIdentifierThere() throws {
        // 24 columns: the line wraps, and "price" is on a later visual line.
        let width = 24 * metrics.characterWidth
        let price = try #require(identifiers.first { $0.name == "price" })
        let rect = try #require(layout(width: width).rects(of: NSRange(displayRange(of: price.range, in: line.text))).first)
        #expect(rect.minY >= metrics.lineHeight)
        #expect(name(at: CGPoint(x: rect.midX, y: rect.midY), width: width) == "price")
        #expect(name(at: CGPoint(x: rect.midX, y: rect.midY - rect.minY), width: width) != "price")
    }
}

@Test func theProgressLabelSaysHowMuchOfTheArchiveHasArrived() {
    #expect(archiveProgressLabel(.downloading(bytes: 12_400_000, total: 65_000_000)) == "Downloading 12 of 65 MB")
    // The label for an archive under 10 MB has one decimal place, with the decimal separator of the Mac's region.
    #expect(archiveProgressLabel(.downloading(bytes: 1_240_000, total: 2_644_487)) == "Downloading \(1.2.formatted()) of \(2.6.formatted()) MB")
    #expect(archiveProgressLabel(.downloading(bytes: 12_400_000, total: nil)) == "Downloading 12 MB")
    #expect(archiveProgressLabel(.downloading(bytes: 0, total: nil)) == "Downloading")
    #expect(archiveProgressLabel(.unpacking(files: 3, total: 9)) == "Unpacking")

    #expect(archiveProgressFraction(.downloading(bytes: 13, total: 65)) == 0.2)
    #expect(archiveProgressFraction(.downloading(bytes: 13, total: nil)) == nil)
    #expect(archiveProgressFraction(.unpacking(files: 0, total: 0)) == 0)
}

/// Downloads a public repository's archive from GitHub, unpacks it, and searches it. It prints
/// the archive's size, the unpacked size, how long each step took, and the Mac's load average:
///
///     HERMES_LIVE_ARCHIVE=apple/swift-argument-parser@<commit> HERMES_LIVE_SYMBOL=ParsableCommand \
///       swift test --filter DiffUITests.LiveArchiveTests
///
/// With `HERMES_LIVE_ZIP=<file>`, the test saves the downloaded archive to the file, and a
/// later run unpacks the file instead of downloading. With `HERMES_LIVE_ROUNDS=<count>`, the
/// test runs the searches that many times, so a profiler has time to sample them.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HERMES_LIVE_ARCHIVE"] != nil))
struct LiveArchiveTests {
    private let clock = ContinuousClock()

    /// Returns how long `work` took, as text in seconds.
    private func seconds(_ work: () async throws -> Void) async rethrows -> String {
        let started = clock.now
        try await work()
        let elapsed = (clock.now - started).components
        return String(format: "%.2f s", Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
    }

    @Test func anArchiveDownloadsUnpacksAndFindsADefinition() async throws {
        let environment = ProcessInfo.processInfo.environment
        let parts = try #require(environment["HERMES_LIVE_ARCHIVE"]).split(whereSeparator: { "/@".contains($0) }).map(String.init)
        try #require(parts.count == 3, "HERMES_LIVE_ARCHIVE is owner/name@commit")
        let symbol = try #require(environment["HERMES_LIVE_SYMBOL"])
        let saved = environment["HERMES_LIVE_ZIP"].map { URL(filePath: $0) }
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "hermes-archive-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }

        // The cache deletes the archive that it unpacks, so the test unpacks a copy of the saved archive.
        var archive = files.temporaryDirectory.appending(path: "hermes-archive-\(UUID().uuidString).zip")
        var downloaded = "none"
        if let saved, files.fileExists(atPath: saved.path) {
            try files.copyItem(at: saved, to: archive)
        } else {
            let reports = OSAllocatedUnfairLock(initialState: (count: 0, bytes: Int64(0), total: Int64?.none))
            downloaded = try await seconds {
                archive = try await GitHubClient().downloadArchive(repository: RepositoryRef(owner: parts[0], name: parts[1]), commit: parts[2]) { bytes, total in
                    reports.withLock { $0 = ($0.count + 1, bytes, total) }
                }
            }
            let last = reports.withLock { $0 }
            downloaded += " (\(last.count) progress reports, the last \(last.bytes) of \(last.total.map(String.init) ?? "an unknown total"))"
            if let saved { try files.copyItem(at: archive, to: saved) }
        }
        let archiveBytes = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0

        var tree = DirectoryTree(directory: root)
        let unpacked = try await seconds { [archive] in
            tree = try await ArchiveCache(root: root) { _, _, _ in archive }.ensureCommit(repo: RepoID(owner: parts[0], name: parts[1]), pullRequestNumber: 1, oid: parts[2])
        }
        let paths = try await tree.listFiles()
        let bytes = try paths.reduce(0) { try $0 + (tree.directory.appending(path: $1).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        print("""
            archive \(parts[0])/\(parts[1]): \(archiveBytes) bytes zipped, \(bytes) bytes in \(paths.count) files unpacked; \
            download \(downloaded), unpack \(unpacked), load average \(loadAverage())
            """)

        var found = DefinitionSearch.Outcome.notFound
        for round in 1...(environment["HERMES_LIVE_ROUNDS"].flatMap(Int.init) ?? 1) {
            let listed = try await seconds { _ = try await tree.listFiles() }
            var matches: [GrepMatch] = []
            let grepped = try await seconds { matches = try await tree.grep(word: symbol) }
            let searched = try await seconds { found = try await DefinitionSearch.find(name: symbol, origin: paths[0], in: tree) }
            var lines = 0
            let referenced = try await seconds { lines = try await ReferenceSearch.find(name: symbol, origin: paths[0], in: tree).locations.count }
            print("""
                round \(round): list files \(listed), grep \(grepped), definition search \(searched), \
                reference search \(referenced) (\(lines) lines), load average \(loadAverage())
                """)
            // Compare the digests of two builds to check that both find the same lines in the same order.
            let digest = matches.reduce(into: 5381) { $0 = ($0 &* 33 &+ $1.line) &* 33 &+ $1.path.utf8.reduce(0) { $0 &* 31 &+ Int($1) } }
            print("round \(round) results: \(matches.count) matches with digest \(digest), definitions \(found)")
        }
        guard case .found(let locations) = found else { Issue.record("no definition of \(symbol)"); return }
        #expect(!locations.isEmpty)
    }

    /// Returns the Mac's one-minute load average. A high average means that other processes were
    /// running during the measurement.
    private func loadAverage() -> String {
        var loads = [0.0]
        getloadavg(&loads, 1)
        return String(format: "%.0f", loads[0])
    }
}
