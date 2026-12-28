import Foundation
import os
import Testing
@testable import RepoKit

/// Stands in for GitHub: it returns a file's text, records each request, and can fail.
private actor Remote {
    private(set) var requests: [String] = []
    private var isFailing = false

    func setFailing(_ failing: Bool) { isFailing = failing }

    func text(of path: String) throws -> String {
        requests.append(path)
        if isFailing { throw URLError(.notConnectedToInternet) }
        return "fetched \(path)\n"
    }
}

struct RemoteCommitTreeTests {
    private let remote = Remote()
    /// The commit's unpacked archive. Nil until a test sets it.
    private let archive = OSAllocatedUnfairLock<MemoryTree?>(initialState: nil)

    private var tree: RemoteCommitTree {
        RemoteCommitTree(archive: { [archive] in archive.withLock { $0 } }, fetch: { [remote] in try await remote.text(of: $0) })
    }

    @Test func withoutTheArchiveAReadFetchesTheFileOnce() async throws {
        let tree = tree
        #expect(try await tree.readFile("a.swift") == "fetched a.swift\n")
        #expect(try await tree.readFile("a.swift") == "fetched a.swift\n")
        #expect(try await tree.readFile("b.swift") == "fetched b.swift\n")
        #expect(await remote.requests == ["a.swift", "b.swift"])
    }

    @Test func theTreeReadsFromTheArchiveOnceTheAppHasIt() async throws {
        let tree = tree
        #expect(try await tree.readFile("a.swift") == "fetched a.swift\n")
        #expect(tree.isPartial)

        archive.withLock { $0 = MemoryTree(files: ["a.swift": "archived a\n", "c.swift": "archived c\n"]) }
        #expect(try await tree.readFile("a.swift") == "archived a\n")
        #expect(try await tree.readFile("c.swift") == "archived c\n")
        #expect(!tree.isPartial)
        #expect(await remote.requests == ["a.swift"])
    }

    @Test func aFileThatTheArchiveLacksIsFetched() async throws {
        archive.withLock { $0 = MemoryTree(files: ["a.swift": "archived a\n"]) }
        #expect(try await tree.readFile("tests/ignored.swift") == "fetched tests/ignored.swift\n")
        #expect(await remote.requests == ["tests/ignored.swift"])
    }

    @Test func overlappingReadsOfOneFileShareARequest() async throws {
        let tree = tree
        async let first = tree.readFile("a.swift")
        async let second = tree.readFile("a.swift")
        #expect(try await [first, second] == ["fetched a.swift\n", "fetched a.swift\n"])
        #expect(await remote.requests == ["a.swift"])
    }

    @Test func aFailedFetchIsTriedAgainOnTheNextRead() async throws {
        let tree = tree
        await remote.setFailing(true)
        await #expect(throws: URLError.self) { try await tree.readFile("a.swift") }
        await remote.setFailing(false)
        #expect(try await tree.readFile("a.swift") == "fetched a.swift\n")
        #expect(await remote.requests == ["a.swift", "a.swift"])
    }

    @Test func withoutTheArchiveASearchCoversTheFetchedFiles() async throws {
        let tree = tree
        _ = try await tree.readFile("a.swift")
        #expect(try await tree.listFiles() == ["a.swift"])
        #expect(try await tree.grep(word: "fetched").map(\.path) == ["a.swift"])

        archive.withLock { $0 = MemoryTree(files: ["z.swift": "let fetched = true\n"]) }
        #expect(try await tree.listFiles() == ["z.swift"])
        #expect(try await tree.grep(word: "fetched").map(\.path) == ["z.swift"])
    }
}
