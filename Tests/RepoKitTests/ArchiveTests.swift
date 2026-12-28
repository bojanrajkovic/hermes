import Foundation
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

@Test func unpackingWritesTheFilesAndSkipsSymbolicLinks() throws {
    let scratch = try Scratch()
    try makeArchive(at: scratch("a.zip"), [
        "demo-abc123/": "", "demo-abc123/README.md": "hello\n", "demo-abc123/src/deep/main.swift": "main()\n",
        "demo-abc123/link": nil,
    ])
    let directory = scratch("octo/demo/abc123")

    try ArchiveCache.unpack(scratch("a.zip"), to: directory)

    #expect(try String(contentsOf: directory.appending(path: "README.md"), encoding: .utf8) == "hello\n")
    #expect(try String(contentsOf: directory.appending(path: "src/deep/main.swift"), encoding: .utf8) == "main()\n")
    #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "link").path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: scratch("octo/demo").path) == ["abc123"])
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

@Test func theCacheDownloadsACommitOnceAndKeepsOneCommitPerRepository() async throws {
    let scratch = try Scratch()
    let downloads = Downloads()
    let cache = ArchiveCache(root: scratch("archives")) { _, commit in try await downloads.archive(in: scratch, commit: commit) }
    #expect(cache.tree(repo: repository, oid: "aaa") == nil)

    async let first = cache.ensureCommit(repo: repository, oid: "aaa")
    async let second = cache.ensureCommit(repo: repository, oid: "aaa")
    let trees = try await [first, second]
    #expect(trees[0] == trees[1])
    #expect(try await trees[0].readFile("src/main.swift") == "let commit = \"aaa\"\n")
    #expect(await downloads.count == 1)
    // The archive file is deleted after it unpacks.
    #expect(!FileManager.default.fileExists(atPath: scratch("download-1.zip").path))

    _ = try await cache.ensureCommit(repo: repository, oid: "aaa")
    #expect(await downloads.count == 1)

    let newer = try await cache.ensureCommit(repo: repository, oid: "bbb")
    #expect(try await newer.readFile("src/main.swift") == "let commit = \"bbb\"\n")
    #expect(cache.tree(repo: repository, oid: "aaa") == nil)
    #expect(cache.tree(repo: repository, oid: "bbb") == newer)
}

@Test(.timeLimit(.minutes(1))) func aCommitAskedForDuringAnotherCommitsDownloadReplacesIt() async throws {
    let scratch = try Scratch()
    let downloads = Downloads()
    let (started, start) = AsyncStream.makeStream(of: Void.self)
    let (released, release) = AsyncStream.makeStream(of: Void.self)
    let cache = ArchiveCache(root: scratch("archives")) { _, commit in
        if commit == "aaa" {
            start.yield()
            for await _ in released { break }
        }
        return try await downloads.archive(in: scratch, commit: commit)
    }

    async let older = cache.ensureCommit(repo: repository, oid: "aaa")
    for await _ in started { break }
    async let newer = cache.ensureCommit(repo: repository, oid: "bbb")
    // Gives the second call time to start waiting for the first call.
    try await Task.sleep(for: .milliseconds(100))
    release.yield()

    _ = try await older
    #expect(try await newer.readFile("src/main.swift") == "let commit = \"bbb\"\n")
    #expect(cache.tree(repo: repository, oid: "aaa") == nil)
    #expect(await downloads.count == 2)
}

@Test func aFailedDownloadLeavesNoCommitAndTheNextCallTriesAgain() async throws {
    let scratch = try Scratch()
    let downloads = Downloads()
    let cache = ArchiveCache(root: scratch("archives")) { _, commit in
        if await downloads.count == 0 {
            _ = try await downloads.archive(in: scratch, commit: commit)
            throw URLError(.networkConnectionLost)
        }
        return try await downloads.archive(in: scratch, commit: commit)
    }

    await #expect(throws: URLError.self) { try await cache.ensureCommit(repo: repository, oid: "aaa") }
    #expect(cache.tree(repo: repository, oid: "aaa") == nil)
    #expect(try await cache.ensureCommit(repo: repository, oid: "aaa").listFiles() == ["src/main.swift"])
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

@Test func aMemoryTreeGrepsWholeWords() async throws {
    let tree = MemoryTree(files: ["b.swift": "total()\nsubtotal()", "a.swift": "let x = 1\n  total"], isPartial: true)
    #expect(try await tree.grep(word: "total") == [
        GrepMatch(path: "a.swift", line: 2, text: "  total"), GrepMatch(path: "b.swift", line: 1, text: "total()"),
    ])
    #expect(tree.isPartial)
    #expect(!DirectoryTree(directory: URL(filePath: "/tmp")).isPartial)
}
