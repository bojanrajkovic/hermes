import DiffKit
import Foundation
import GitHubKit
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

    @Test func referencesOfAPartialTreeAreMarkedPartial() async throws {
        let model = DefinitionModel(fetchStatus: "")
        model.tree = { MemoryTree(files: ["a.swift": "total()"], isPartial: true) }

        model.lookUp(.references, name: "total", from: "a.swift")
        let page = try await settled(model)

        #expect(page.isPartial)
        #expect(page.lookup == .references)
        #expect(page.origin == "a.swift")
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
        layout(width: width).identifier(at: point, of: line, among: identifiers)?.name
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

/// Downloads a public repository's archive from GitHub, unpacks it, and searches it. It prints
/// the archive's size, the unpacked size, and how long each step took:
///
///     HERMES_LIVE_ARCHIVE=apple/swift-argument-parser@<commit> HERMES_LIVE_SYMBOL=ParsableCommand \
///       swift test --filter DiffUITests.LiveArchiveTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HERMES_LIVE_ARCHIVE"] != nil))
struct LiveArchiveTests {
    @Test func anArchiveDownloadsUnpacksAndFindsADefinition() async throws {
        let environment = ProcessInfo.processInfo.environment
        let parts = try #require(environment["HERMES_LIVE_ARCHIVE"]).split(whereSeparator: { "/@".contains($0) }).map(String.init)
        try #require(parts.count == 3, "HERMES_LIVE_ARCHIVE is owner/name@commit")
        let symbol = try #require(environment["HERMES_LIVE_SYMBOL"])
        let root = FileManager.default.temporaryDirectory.appending(path: "hermes-archive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let client = GitHubClient()
        let clock = ContinuousClock()

        let downloadStarted = clock.now
        let archive = try await client.downloadArchive(repository: RepositoryRef(owner: parts[0], name: parts[1]), commit: parts[2])
        let downloaded = clock.now - downloadStarted
        let archiveBytes = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0

        let unpackStarted = clock.now
        let tree = try await ArchiveCache(root: root) { _, _ in archive }.ensureCommit(repo: RepoID(owner: parts[0], name: parts[1]), oid: parts[2])
        let unpacked = clock.now - unpackStarted
        let files = try await tree.listFiles()
        let bytes = try files.reduce(0) { try $0 + (tree.directory.appending(path: $1).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        let searchStarted = clock.now
        let found = try await DefinitionSearch.find(name: symbol, origin: files[0], in: tree)
        let searched = clock.now - searchStarted
        let referencesStarted = clock.now
        let references = try await ReferenceSearch.find(name: symbol, origin: files[0], in: tree)
        let referenced = clock.now - referencesStarted

        print("""
            archive \(parts[0])/\(parts[1]): \(archiveBytes) bytes zipped, \(bytes) bytes in \(files.count) files unpacked; \
            download \(downloaded), unpack \(unpacked), definition search \(searched), reference search \(referenced) \
            (\(references.locations.count) lines)
            """)
        guard case .found(let locations) = found else { Issue.record("no definition of \(symbol)"); return }
        #expect(!locations.isEmpty)
    }
}
