import Foundation
import os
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

/// How far the cache has got with a commit's archive.
public enum ArchiveProgress: Equatable, Sendable {
    /// The archive is downloading. `total` is nil when GitHub doesn't send the archive's size.
    case downloading(bytes: Int64, total: Int64?)
    /// The archive's files are unpacking.
    case unpacking(files: Int, total: Int)
}

/// Unpacked archives of commits, kept so the iOS app can read and search a pull request's
/// repository, which it can't clone. It is the iOS counterpart of `RepoCache`.
///
/// Each commit has a directory, `<root>/<owner>/<name>/<commit>`. Inside it, the `files`
/// directory has the commit's files and the `paths` file lists their paths. A search reads
/// `paths` instead of walking `files`. The cache keeps one commit per repository: unpacking a
/// commit deletes the repository's other commits. Calls for the same repository run one at a
/// time, and calls for different repositories run concurrently.
public actor ArchiveCache {
    /// `Library/Caches/Hermes/archives`. iOS can delete it while the app isn't running.
    public static var defaultRoot: URL {
        URL.cachesDirectory.appending(path: "Hermes/archives", directoryHint: .isDirectory)
    }

    private let root: URL
    private let download: Download
    /// The progress of each commit that is downloading or unpacking, by the commit's directory.
    private nonisolated let progress = OSAllocatedUnfairLock(initialState: [URL: ArchiveProgress]())
    /// The commit that the cache is downloading and unpacking for each repository, by the repository's key.
    private var running: [String: (oid: String, task: Task<DirectoryTree, any Error>)] = [:]

    /// Downloads a repository's zip archive at a commit and returns the file's URL. It calls its
    /// last parameter as the download proceeds, with the bytes received so far and the archive's
    /// size, which is nil when the server doesn't send it.
    public typealias Download = @Sendable (RepoID, String, @escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL

    /// - Parameters:
    ///   - root: The directory that contains the unpacked commits. The cache creates it on first use.
    ///   - download: Downloads a commit's archive. The cache deletes the file after unpacking it.
    public init(root: URL = ArchiveCache.defaultRoot, download: @escaping Download) {
        self.root = root
        self.download = download
    }

    /// Returns the files of a commit that the cache has already unpacked, or nil when the cache
    /// doesn't have the commit.
    public nonisolated func tree(repo: RepoID, oid: String) -> DirectoryTree? {
        // A commit is whole when its directory has the list of paths, because an unpack writes the
        // list last and a deletion removes it first.
        let directory = directory(repo: repo, oid: oid)
        var isDirectory: ObjCBool = false
        let hasList = FileManager.default.fileExists(atPath: directory.appending(path: "paths").path, isDirectory: &isDirectory)
        return hasList && !isDirectory.boolValue ? Self.tree(in: directory) : nil
    }

    /// Returns the progress of a commit's download or unpack. Returns nil when the cache isn't
    /// downloading or unpacking the commit, and before the first bytes of its archive arrive.
    public nonisolated func progress(repo: RepoID, oid: String) -> ArchiveProgress? {
        let directory = directory(repo: repo, oid: oid)
        return progress.withLock { $0[directory] }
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

        let (directory, download, progress) = (directory(repo: repo, oid: oid), download, progress)
        let task = Task {
            defer { progress.withLock { $0[directory] = nil } }
            let archive = try await download(repo, oid) { bytes, total in
                progress.withLock { $0[directory] = .downloading(bytes: bytes, total: total) }
            }
            defer { try? FileManager.default.removeItem(at: archive) }
            try Self.unpack(archive, to: directory) { files, total in
                progress.withLock { $0[directory] = .unpacking(files: files, total: total) }
            }
            return Self.tree(in: directory)
        }
        running[repo.key] = (oid, task)
        // A call that waited for this task may have removed it and started the next one.
        defer { if running[repo.key]?.task == task { running[repo.key] = nil } }
        return try await task.value
    }

    private nonisolated func directory(repo: RepoID, oid: String) -> URL {
        root.appending(path: "\(repo.key)/\(oid)", directoryHint: .isDirectory)
    }

    /// Returns the tree for a commit's directory. The tree reads the commit's files from `files`
    /// and the list of their paths from `paths`.
    private static func tree(in directory: URL) -> DirectoryTree {
        DirectoryTree(directory: directory.appending(path: "files", directoryHint: .isDirectory), pathList: directory.appending(path: "paths"))
    }

    /// Unpacks a zip archive's files into `directory` and writes the list of their paths there.
    /// It then deletes everything else in the directory's parent: the repository's other commits,
    /// and what a failed unpack left.
    ///
    /// The files unpack into a temporary directory that is renamed at the end, so `directory`
    /// exists only when it has every file.
    ///
    /// - Parameter progress: A closure that `unpack` calls before it unpacks each file. Its
    ///   arguments are the number of files unpacked so far and the number of files in the archive.
    static func unpack(_ archive: URL, to directory: URL, progress: (Int, Int) -> Void = { _, _ in }) throws {
        let files = FileManager.default
        let parent = directory.deletingLastPathComponent()
        let partial = parent.appending(path: "\(directory.lastPathComponent).partial", directoryHint: .isDirectory)
        try? files.removeItem(at: partial)
        let unpacked = tree(in: partial)
        try files.createDirectory(at: unpacked.directory, withIntermediateDirectories: true)

        let zip = try Archive(url: archive, accessMode: .read)
        // A symbolic link is skipped, so no later entry can be written through one to a place outside the directory.
        let entries = zip.filter { $0.type == .file }
        var paths: [String] = []
        var parents: Set<URL> = []
        for (index, entry) in entries.enumerated() {
            progress(index, entries.count)
            guard let path = try archiveEntryDestination(entry.path) else { continue }
            let file = unpacked.directory.appending(path: path)
            let parent = file.deletingLastPathComponent()
            if parents.insert(parent).inserted { try files.createDirectory(at: parent, withIntermediateDirectories: true) }
            // The unpack writes each file itself, because `extract(_:to:)` also checks for an existing
            // file and sets the file's attributes. A search needs neither step, and both slow the unpack.
            // Without the check, a file whose path differs from an earlier file's only in case overwrites
            // the earlier file on a case-insensitive file system.
            let descriptor = open(file.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o644)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            _ = try zip.extract(entry) { try handle.write(contentsOf: $0) }
            paths.append(path)
        }
        try unpacked.savePaths(paths)
        // `directory` exists without a list of paths when an earlier build unpacked the commit.
        try? files.removeItem(at: directory)
        try files.moveItem(at: partial, to: directory)

        for other in try files.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil) where other.lastPathComponent != directory.lastPathComponent {
            // Remove the list of paths first. `tree(repo:oid:)` then returns nil for this commit even
            // if the app stops before the next line deletes the rest of the directory.
            try? files.removeItem(at: other.appending(path: "paths"))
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
