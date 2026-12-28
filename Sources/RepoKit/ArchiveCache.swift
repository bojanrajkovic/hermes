import Foundation
import ZIPFoundation

/// An error from unpacking a repository's archive.
public enum ArchiveError: Error, Equatable, LocalizedError {
    /// An entry's path points outside the directory that the archive unpacks into.
    case unsafeEntry(String)

    public var errorDescription: String? {
        switch self {
        case .unsafeEntry(let path): "The archive has a file that would unpack outside its folder: \(path)"
        }
    }
}

/// Unpacked archives of commits, kept so the iOS app can read and search a pull request's
/// repository, which it can't clone. It is the iOS counterpart of `RepoCache`.
///
/// Each commit's files are in `<root>/<owner>/<name>/<commit>`. The cache keeps one commit per
/// repository: unpacking a commit deletes the repository's other commits. Calls for the same
/// repository run one at a time, and calls for different repositories run concurrently.
public actor ArchiveCache {
    /// `Library/Caches/Hermes/archives`. iOS can delete it while the app isn't running.
    public static var defaultRoot: URL {
        URL.cachesDirectory.appending(path: "Hermes/archives", directoryHint: .isDirectory)
    }

    private let root: URL
    private let download: @Sendable (RepoID, String) async throws -> URL
    /// The commit that the cache is downloading and unpacking for each repository, by the repository's key.
    private var running: [String: (oid: String, task: Task<DirectoryTree, any Error>)] = [:]

    /// - Parameters:
    ///   - root: The directory that contains the unpacked commits. The cache creates it on first use.
    ///   - download: Downloads a repository's zip archive at a commit and returns the file's
    ///     URL. The cache deletes the file after unpacking it.
    public init(root: URL = ArchiveCache.defaultRoot, download: @escaping @Sendable (RepoID, String) async throws -> URL) {
        self.root = root
        self.download = download
    }

    /// Returns the files of a commit that the cache has already unpacked, or nil when the cache
    /// doesn't have the commit.
    public nonisolated func tree(repo: RepoID, oid: String) -> DirectoryTree? {
        let directory = directory(repo: repo, oid: oid)
        return FileManager.default.fileExists(atPath: directory.path) ? DirectoryTree(directory: directory) : nil
    }

    /// Returns a commit's files. It downloads and unpacks the commit's archive first, unless the
    /// cache already has the commit. Concurrent calls for one commit share one download. The download continues when
    /// the caller's task is cancelled, so the next call finds the commit.
    ///
    /// - Throws: The download's error, `ArchiveError.unsafeEntry` for an archive with an entry
    ///   outside its folder, or a file error when the archive can't be unpacked.
    public func ensureCommit(repo: RepoID, oid: String) async throws -> DirectoryTree {
        if let tree = tree(repo: repo, oid: oid) { return tree }
        if let current = running[repo.key] {
            if current.oid == oid { return try await current.task.value }
            // Unpacking a commit deletes the repository's other commits, so wait for the running unpack to finish.
            _ = try? await current.task.value
            // This call can resume before the call that started the task has removed it from `running`.
            // Awaiting a finished task doesn't suspend, so without this removal the recursive call below
            // would never suspend, and the other call would never run.
            if running[repo.key]?.task == current.task { running[repo.key] = nil }
            return try await ensureCommit(repo: repo, oid: oid)
        }

        let (directory, download) = (directory(repo: repo, oid: oid), download)
        let task = Task {
            let archive = try await download(repo, oid)
            defer { try? FileManager.default.removeItem(at: archive) }
            try Self.unpack(archive, to: directory)
            return DirectoryTree(directory: directory)
        }
        running[repo.key] = (oid, task)
        // A call that waited for this task may have removed it and started the next one.
        defer { if running[repo.key]?.task == task { running[repo.key] = nil } }
        return try await task.value
    }

    private nonisolated func directory(repo: RepoID, oid: String) -> URL {
        root.appending(path: "\(repo.key)/\(oid)", directoryHint: .isDirectory)
    }

    /// Unpacks a zip archive's files into `directory`, then deletes everything else in the
    /// directory's parent: the repository's other commits, and what a failed unpack left.
    ///
    /// The files unpack into a temporary directory that is renamed at the end, so `directory`
    /// exists only when it has every file.
    static func unpack(_ archive: URL, to directory: URL) throws {
        let files = FileManager.default
        let parent = directory.deletingLastPathComponent()
        let partial = parent.appending(path: "\(directory.lastPathComponent).partial", directoryHint: .isDirectory)
        try? files.removeItem(at: partial)
        try files.createDirectory(at: partial, withIntermediateDirectories: true)

        let zip = try Archive(url: archive, accessMode: .read)
        // A symbolic link is skipped, so no later entry can be written through one to a place outside the directory.
        for entry in zip where entry.type == .file {
            guard let path = try archiveEntryDestination(entry.path) else { continue }
            _ = try zip.extract(entry, to: partial.appending(path: path))
        }
        try files.moveItem(at: partial, to: directory)

        for other in try files.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) where other.lastPathComponent != directory.lastPathComponent {
            try? files.removeItem(at: other)
        }
    }
}

/// Maps an archive entry's path to the path that its file unpacks to, relative to the directory
/// that the archive unpacks into.
///
/// GitHub puts every file of an archive under one top directory, named after the repository
/// and the commit. The result leaves that directory out, so `owner-name-abc123/Sources/a.swift`
/// unpacks to `Sources/a.swift`.
///
/// - Parameter path: The entry's path as the archive stores it.
/// - Returns: Nil for an entry that isn't under the top directory.
/// - Throws: `ArchiveError.unsafeEntry` for an absolute path and for a path with a `..`
///   component. Either could point to a file outside the directory.
func archiveEntryDestination(_ path: String) throws -> String? {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !path.hasPrefix("/"), !parts.contains(".."), !path.contains("\0") else { throw ArchiveError.unsafeEntry(path) }
    let kept = parts.dropFirst().filter { !$0.isEmpty && $0 != "." }
    return kept.isEmpty ? nil : kept.joined(separator: "/")
}
