import Foundation

/// A commit's files for an app that can't clone the repository. It is the iOS counterpart of
/// `CommitTree`.
///
/// The tree reads a file from the commit's unpacked archive when the app has it. Until then,
/// it fetches the one file and keeps its text in memory, so it fetches each file once. A
/// caller reads the same way in both cases.
///
/// An archive can lack a file that the commit has: GitHub leaves out the paths that the
/// repository marks `export-ignore`, and the app doesn't unpack symbolic links. The tree
/// fetches such a file too.
///
/// Without the archive, the tree can list and search only the files that it has fetched, so
/// `isPartial` is true.
public actor RemoteCommitTree: SourceTree {
    private let archive: @Sendable () -> (any SourceTree)?
    private let fetch: @Sendable (String) async throws -> String
    /// The text of each file fetched so far, by path.
    private var fetched: [String: String] = [:]
    /// The requests that are running, by path. Overlapping reads of one file share a request.
    private var fetches: [String: Task<String, any Error>] = [:]

    /// - Parameters:
    ///   - archive: Returns the commit's unpacked archive, or nil while the app doesn't have
    ///     it. The tree calls this closure on every read, so it reads from the archive as soon
    ///     as the app has one.
    ///   - fetch: Loads one file's text at the commit, by path.
    public init(
        archive: @escaping @Sendable () -> (any SourceTree)?, fetch: @escaping @Sendable (String) async throws -> String
    ) {
        self.archive = archive
        self.fetch = fetch
    }

    public nonisolated var isPartial: Bool { archive() == nil }

    /// - Throws: The error that `fetch` throws, when neither the archive nor the fetched files
    ///   have the file. The tree doesn't store a failed fetch, so the next read fetches again.
    public func readFile(_ path: String) async throws -> String {
        if let text = try? await archive()?.readFile(path) { return text }
        if let text = fetched[path] { return text }
        let task = fetches[path] ?? Task { [fetch] in try await fetch(path) }
        fetches[path] = task
        defer { fetches[path] = nil }
        let text = try await task.value
        fetched[path] = text
        return text
    }

    public func listFiles() async throws -> [String] {
        try await searched.listFiles()
    }

    public func grep(word: String) async throws -> [GrepMatch] {
        try await searched.grep(word: word)
    }

    /// The files that a search covers: the archive, or else the fetched files.
    private var searched: any SourceTree {
        archive() ?? MemoryTree(files: fetched, isPartial: true)
    }
}
