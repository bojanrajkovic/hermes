import Foundation
import os
import Testing
import ZIPFoundation
@testable import RepoKit

// MARK: - Helpers

/// Writes a zip archive with these entries. An entry whose text is nil is a symbolic link to `/etc/hosts`.
private func makeArchive(at url: URL, _ entries: KeyValuePairs<String, String?>) throws {
    let archive = try Archive(url: url, accessMode: .create)
    for (path, text) in entries {
        let data = Data((text ?? "/etc/hosts").utf8)
        try archive.addEntry(with: path, type: text == nil ? .symlink : .file, uncompressedSize: Int64(data.count)) { position, size in
            data.subdata(in: Int(position)..<Int(position) + size)
        }
    }
}

private let repository = RepoID(owner: "Octo", name: "Demo")

/// Counts the downloads of a cache, and makes each archive when the cache asks for it.
private actor Downloads {
    private(set) var count = 0

    func archive(in scratch: Scratch, commit: String) throws -> URL {
        count += 1
        let url = scratch("download-\(count).zip")
        try makeArchive(at: url, ["demo-\(commit)/": "", "demo-\(commit)/src/main.swift": "let commit = \"\(commit)\"\n"])
        return url
    }
}

// MARK: - Entry paths

@Test(arguments: [
    ("demo-abc123/Sources/a.swift", "Sources/a.swift"),
    ("demo-abc123/./docs//guide.md", "docs/guide.md"),
    ("demo-abc123/a..b/c.txt", "a..b/c.txt"),
])
func anArchiveEntryUnpacksWithoutTheTopDirectory(path: String, destination: String) throws {
    #expect(try archiveEntryDestination(path) == destination)
}

@Test(arguments: ["demo-abc123/", "demo-abc123", "README.md", ""])
func anArchiveEntryOutsideTheTopDirectoryIsSkipped(path: String) throws {
    #expect(try archiveEntryDestination(path) == nil)
}

@Test(arguments: ["demo-abc123/../../evil.txt", "../evil.txt", "demo-abc123/a/../../../evil.txt", "/etc/passwd", "demo-abc123/.."])
func anArchiveEntryThatPointsOutsideTheDirectoryIsRejected(path: String) {
    #expect(throws: ArchiveError.unsafeEntry(path)) { try archiveEntryDestination(path) }
}

// MARK: - Unpacking

@Test func unpackingWritesTheFilesAndTheirPathsAndSkipsSymbolicLinks() throws {
    let scratch = try Scratch()
    try makeArchive(at: scratch("a.zip"), [
        "demo-abc123/": "", "demo-abc123/src/deep/main.swift": "main()\n", "demo-abc123/README.md": "hello\n",
        "demo-abc123/link": nil,
    ])
    let directory = scratch("octo/demo/abc123")
    var progress: [[Int]] = []

    try ArchiveCache.unpack(scratch("a.zip"), to: directory) { progress.append([$0, $1]) }

    let files = directory.appending(path: "files")
    #expect(try String(contentsOf: files.appending(path: "README.md"), encoding: .utf8) == "hello\n")
    #expect(try String(contentsOf: files.appending(path: "src/deep/main.swift"), encoding: .utf8) == "main()\n")
    #expect(!FileManager.default.fileExists(atPath: files.appending(path: "link").path))
    #expect(try String(contentsOf: directory.appending(path: "paths"), encoding: .utf8) == "README.md\0src/deep/main.swift")
    // The total counts only files, so it excludes the archive's directory entry and its symbolic link.
    #expect(progress == [[0, 2], [1, 2]])
    #expect(try FileManager.default.contentsOfDirectory(atPath: scratch("octo/demo").path) == ["abc123"])
}

@Test func unpackingReplacesADirectoryWithoutAListOfPaths() throws {
    let scratch = try Scratch()
    try makeArchive(at: scratch("a.zip"), ["demo-abc123/README.md": "hello\n"])
    let directory = scratch("octo/demo/abc123")
    try write("old\n", to: directory.appending(path: "README.md"))

    try ArchiveCache.unpack(scratch("a.zip"), to: directory)

    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["files", "paths"])
}

@Test func pathsThatDifferOnlyInCaseBothUnpack() throws {
    let scratch = try Scratch()
    try makeArchive(at: scratch("a.zip"), ["demo-abc123/README.md": "upper\n", "demo-abc123/readme.md": "lower\n"])
    let directory = scratch("octo/demo/abc123")

    try ArchiveCache.unpack(scratch("a.zip"), to: directory)

    // A file system that ignores case keeps one file, with the later entry's text.
    #expect(try String(contentsOf: directory.appending(path: "files/readme.md"), encoding: .utf8) == "lower\n")
    #expect(try String(contentsOf: directory.appending(path: "paths"), encoding: .utf8) == "README.md\0readme.md")
}

@Test func anArchiveWithAnEntryOutsideItsFolderIsNotUnpacked() throws {
    let scratch = try Scratch()
    try makeArchive(at: scratch("a.zip"), ["demo-abc123/README.md": "hello\n", "demo-abc123/../../../evil.txt": "evil\n"])
    let directory = scratch("octo/demo/abc123")

    #expect(throws: ArchiveError.self) { try ArchiveCache.unpack(scratch("a.zip"), to: directory) }

    #expect(!FileManager.default.fileExists(atPath: directory.path))
    #expect(!FileManager.default.fileExists(atPath: scratch("evil.txt").path))
    #expect(!FileManager.default.fileExists(atPath: scratch("octo/evil.txt").path))
}

// MARK: - Cache

@Test func theCacheDownloadsACommitOnceAndKeepsItAfterUnpackingAnotherCommit() async throws {
    let scratch = try Scratch()
    let downloads = Downloads()
    let cache = ArchiveCache(root: scratch("archives")) { _, commit, _ in try await downloads.archive(in: scratch, commit: commit) }
    #expect(cache.tree(repo: repository, oid: "aaa") == nil)

    async let first = cache.ensureCommit(repo: repository, pullRequestNumber: 1, oid: "aaa")
    async let second = cache.ensureCommit(repo: repository, pullRequestNumber: 1, oid: "aaa")
    let trees = try await [first, second]
    #expect(trees[0] == trees[1])
    #expect(try await trees[0].readFile("src/main.swift") == "let commit = \"aaa\"\n")
    #expect(await downloads.count == 1)
    // The archive file is deleted after it unpacks.
    #expect(!FileManager.default.fileExists(atPath: scratch("download-1.zip").path))

    _ = try await cache.ensureCommit(repo: repository, pullRequestNumber: 1, oid: "aaa")
    #expect(await downloads.count == 1)

    let newer = try await cache.ensureCommit(repo: repository, pullRequestNumber: 1, oid: "bbb")
    #expect(try await newer.readFile("src/main.swift") == "let commit = \"bbb\"\n")
    #expect(cache.tree(repo: repository, oid: "aaa") == trees[0])
    #expect(cache.tree(repo: repository, oid: "bbb") == newer)
}

@Test func aCommitExpiresSevenDaysAfterItsLastUse() {
    let lastUsed = Date(timeIntervalSince1970: 1_800_000_000)
    let week: TimeInterval = 7 * 24 * 60 * 60
    #expect(!isExpired(lastUsed: lastUsed, now: lastUsed + week - 1))
    #expect(isExpired(lastUsed: lastUsed, now: lastUsed + week))
    // The device's clock can move back.
    #expect(!isExpired(lastUsed: lastUsed, now: lastUsed - week))
}

@Test func removeExpiredDeletesOnlyExpiredCommits() async throws {
    let scratch = try Scratch()
    let downloads = Downloads()
    let start = Date()
    let days = OSAllocatedUnfairLock(initialState: 0.0)
    func makeCache() -> ArchiveCache {
        ArchiveCache(root: scratch("archives"), now: { start + days.withLock { $0 } * 24 * 60 * 60 }) { _, commit, _ in
            try await downloads.archive(in: scratch, commit: commit)
        }
    }
    let cache = makeCache()
    // The cache's directory doesn't exist yet.
    await cache.removeExpired()
    for commit in ["aaa", "bbb"] { _ = try await cache.ensureCommit(repo: repository, pullRequestNumber: 1, oid: commit) }

    days.withLock { $0 = 5 }
    _ = try await cache.ensureCommit(repo: repository, pullRequestNumber: 1, oid: "bbb")
    days.withLock { $0 = 8 }
    // A new cache reads the dates that the first one saved, as the app does after a relaunch.
    await makeCache().removeExpired()

    #expect(try FileManager.default.contentsOfDirectory(atPath: scratch("archives/octo/demo").path) == ["bbb"])
    #expect(cache.tree(repo: repository, oid: "bbb") != nil)
    #expect(await downloads.count == 2)
}

@Test(.timeLimit(.minutes(1))) func aNewHeadCommitStopsTheOldCommitsDownload() async throws {
    let scratch = try Scratch()
    let downloads = Downloads()
    let (started, start) = AsyncStream.makeStream(of: Void.self)
    let isFirst = OSAllocatedUnfairLock(initialState: true)
    let cache = ArchiveCache(root: scratch("archives")) { _, commit, _ in
        if isFirst.withLock({ let first = $0; $0 = false; return first }) {
            start.yield()
            try await Task.sleep(for: .seconds(600))
        }
        return try await downloads.archive(in: scratch, commit: commit)
    }

    let older = Task { try await cache.ensureCommit(repo: repository, pullRequestNumber: 1, oid: "aaa") }
    for await _ in started { break }
    await cache.cancelDownloads(repo: repository, pullRequestNumber: 1, except: "bbb")
    // The cancelled download may still be running when this call starts. The call waits for that download to stop, then starts a new one.
    let again = try await cache.ensureCommit(repo: repository, pullRequestNumber: 2, oid: "aaa")

    await #expect(throws: CancellationError.self) { try await older.value }
    #expect(try await again.readFile("src/main.swift") == "let commit = \"aaa\"\n")
    #expect(await downloads.count == 1)
}

@Test(.timeLimit(.minutes(1))) func aDownloadContinuesWhileAnotherPullRequestNeedsTheCommit() async throws {
    let scratch = try Scratch()
    let downloads = Downloads()
    let (started, start) = AsyncStream.makeStream(of: Void.self)
    let (released, release) = AsyncStream.makeStream(of: Void.self)
    let cache = ArchiveCache(root: scratch("archives")) { _, commit, _ in
        start.yield()
        for await _ in released { break }
        try Task.checkCancellation()
        return try await downloads.archive(in: scratch, commit: commit)
    }

    async let first = cache.ensureCommit(repo: repository, pullRequestNumber: 1, oid: "aaa")
    for await _ in started { break }
    async let second = cache.ensureCommit(repo: repository, pullRequestNumber: 2, oid: "aaa")
    // Gives the second call time to join the download.
    try await Task.sleep(for: .milliseconds(100))
    await cache.cancelDownloads(repo: repository, pullRequestNumber: 1, except: "bbb")
    release.yield()

    let trees = try await [first, second]
    #expect(trees[0] == trees[1])
    #expect(await downloads.count == 1)
}

@Test func aCancelledUnpackDeletesItsTemporaryDirectory() async throws {
    let scratch = try Scratch()
    try makeArchive(at: scratch("a.zip"), ["demo-abc123/README.md": "hello\n"])

    let unpack = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try ArchiveCache.unpack(scratch("a.zip"), to: scratch("octo/demo/abc123"))
    }

    await #expect(throws: CancellationError.self) { try await unpack.value }
    #expect(try FileManager.default.contentsOfDirectory(atPath: scratch("octo/demo").path).isEmpty)
}

@Test func aFailedDownloadLeavesNoCommitAndTheNextCallTriesAgain() async throws {
    let scratch = try Scratch()
    let downloads = Downloads()
    let cache = ArchiveCache(root: scratch("archives")) { _, commit, _ in
        if await downloads.count == 0 {
            _ = try await downloads.archive(in: scratch, commit: commit)
            throw URLError(.networkConnectionLost)
        }
        return try await downloads.archive(in: scratch, commit: commit)
    }

    await #expect(throws: URLError.self) { try await cache.ensureCommit(repo: repository, pullRequestNumber: 1, oid: "aaa") }
    #expect(cache.tree(repo: repository, oid: "aaa") == nil)
    #expect(try await cache.ensureCommit(repo: repository, pullRequestNumber: 1, oid: "aaa").listFiles() == ["src/main.swift"])
}

// MARK: - Directory tree

@Test func aDirectoryTreeFindsTheLinesThatGitGrepFinds() async throws {
    let scratch = try Scratch()
    var files = grepFixture
    files["src/words.swift"] = "let subtotal = total_count\nlet total = 1 // total\ntotal\n\ttotal()"
    let repo = scratch("repo")
    try await makeRepo(at: repo, files: files)
    try Data([0x00, 0x01] + Array("render".utf8)).write(to: repo.appending(path: "binary.dat"))
    try await git("add", "-A", in: repo)
    try await git("commit", "--quiet", "-m", "binary", in: repo)
    let commit = CommitTree(gitDirectory: repo.appending(path: ".git"), oid: try await git("rev-parse", "HEAD", in: repo))

    // The same files without a `.git` directory, as an unpacked archive has them.
    let plain = scratch("plain")
    for (path, text) in files { try write(text, to: plain.appending(path: path)) }
    try Data([0x00, 0x01] + Array("render".utf8)).write(to: plain.appending(path: "binary.dat"))
    let directory = DirectoryTree(directory: plain)

    for word in ["render", "total", "nowhere", "func"] {
        #expect(try await directory.grep(word: word) == commit.grep(word: word), "\(word)")
    }
    #expect(try await directory.grep(word: "total").map(\.line) == [2, 3, 4])
    #expect(try await directory.grep(word: "").isEmpty)
    #expect(try await directory.listFiles() == commit.listFiles() )
    #expect(try await directory.readFile("docs/notes.md") == files["docs/notes.md"])
}

@Test func aDirectoryTreeGrepStopsAtTheMatchLimit() async throws {
    let scratch = try Scratch()
    let lines = String(repeating: "total\n", count: 300)
    for name in ["a.txt", "b.txt", "c.txt"] { try write(lines, to: scratch("tree/\(name)")) }
    try write(String(repeating: "x", count: 1_000) + " total\n", to: scratch("tree/0.txt"))

    let matches = try await DirectoryTree(directory: scratch("tree")).grep(word: "total")

    #expect(matches.count == SourceTreeLimits.matches)
    #expect(matches[0].text.count == SourceTreeLimits.lineLength)
    #expect(Set(matches.map(\.path)) == ["0.txt", "a.txt", "b.txt"])
}

@Test func aDirectoryTreeSearchesManyFilesInPathOrderUpToTheMatchLimit() async throws {
    let scratch = try Scratch()
    // Each of 300 files has three matching lines. The 300 files are more than the tree searches
    // as one group. The 900 matches are more than the limit, so the search reaches the limit in
    // the middle of a file.
    let paths = (0..<300).map { String(format: "src/%03d.txt", $0) }
    for path in paths { try write("total\nother\ntotal()\n  total\n", to: scratch("tree/\(path)")) }
    let serial = paths.flatMap { path in
        [GrepMatch(path: path, line: 1, text: "total"), GrepMatch(path: path, line: 3, text: "total()"), GrepMatch(path: path, line: 4, text: "  total")]
    }

    let matches = try await DirectoryTree(directory: scratch("tree")).grep(word: "total")

    #expect(matches == Array(serial.prefix(SourceTreeLimits.matches)))
}

@Test func aCancelledSearchThrowsInsteadOfReturningSomeOfTheMatches() async throws {
    let scratch = try Scratch()
    try write("total\n", to: scratch("tree/a.txt"))
    let tree = DirectoryTree(directory: scratch("tree"))

    let search = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await tree.grep(word: "total")
    }

    await #expect(throws: CancellationError.self) { try await search.value }
}

@Test func anUnpackedCommitIsListedAndSearchedFromItsSavedPaths() async throws {
    let scratch = try Scratch()
    try makeArchive(at: scratch("a.zip"), [
        "demo-abc123/src/b.swift": "total()\n", "demo-abc123/node_modules/pkg/index.js": "total()\n", "demo-abc123/a.swift": "let total = 1\n",
    ])
    let cache = ArchiveCache(root: scratch("archives")) { _, _, _ in scratch("a.zip") }
    let saved = try await cache.ensureCommit(repo: repository, pullRequestNumber: 1, oid: "abc123")
    let walked = DirectoryTree(directory: saved.directory)

    #expect(try await saved.listFiles() == ["a.swift", "node_modules/pkg/index.js", "src/b.swift"])
    #expect(try await saved.listFiles() == walked.listFiles())
    #expect(try await saved.grep(word: "total").map(\.path) == ["a.swift", "src/b.swift"])
    #expect(try await saved.grep(word: "total") == walked.grep(word: "total"))

    // A file that appears later isn't in the saved paths: the tree reads the list, not the directory.
    try write("total\n", to: saved.directory.appending(path: "later.swift"))
    #expect(try await saved.listFiles().count == 3)
}

@Test func aMemoryTreeGrepsWholeWords() async throws {
    let tree = MemoryTree(files: ["b.swift": "total()\nsubtotal()", "a.swift": "let x = 1\n  total"], isPartial: true)
    #expect(try await tree.grep(word: "total") == [
        GrepMatch(path: "a.swift", line: 2, text: "  total"), GrepMatch(path: "b.swift", line: 1, text: "total()"),
    ])
    #expect(tree.isPartial)
    #expect(!DirectoryTree(directory: URL(filePath: "/tmp")).isPartial)
}
