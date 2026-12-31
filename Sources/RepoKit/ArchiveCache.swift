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
/// `paths` instead of walking `files`. The modification date of a commit's directory is the
/// time of the commit's last use. `removeExpired()` reads it to find the commits to delete.
public actor ArchiveCache {
    /// `Library/Caches/Hermes/archives`. iOS can delete it while the app isn't running.
    public static var defaultRoot: URL {
        URL.cachesDirectory.appending(path: "Hermes/archives", directoryHint: .isDirectory)
    }

    private let root: URL
    private let now: @Sendable () -> Date
    private let download: Download
    /// The progress of each commit that is downloading or unpacking, by the commit's directory.
    private nonisolated let progress = OSAllocatedUnfairLock(initialState: [URL: ArchiveProgress]())
    /// The commits that are downloading or unpacking, by the commit's directory.
    private var running: [URL: Running] = [:]

    /// One commit's download and unpack.
    private struct Running {
        /// The commit's repository.
        let repository: RepoID
        let task: Task<DirectoryTree, any Error>
        /// The numbers of the pull requests that need the commit.
        var pullRequests: Set<Int>
    }

    /// Downloads a repository's zip archive at a commit and returns the file's URL. It calls its
    /// last parameter as the download proceeds, with the bytes received so far and the archive's
    /// size, which is nil when the server doesn't send it.
    public typealias Download = @Sendable (RepoID, String, @escaping @Sendable (Int64, Int64?) -> Void) async throws -> URL

    /// - Parameters:
    ///   - root: The directory that contains the unpacked commits. The cache creates it on first use.
    ///   - now: Returns the current time.
    ///   - download: Downloads a commit's archive. The cache deletes the file after unpacking it.
    public init(root: URL = ArchiveCache.defaultRoot, now: @escaping @Sendable () -> Date = { .now }, download: @escaping Download) {
        self.root = root
        self.now = now
        self.download = download
    }

    /// Returns the files of a commit that the cache has already unpacked, or nil when the cache
    /// doesn't have the commit. When the cache has the commit, this method also updates the
    /// commit's last-used time.
    public nonisolated func tree(repo: RepoID, oid: String) -> DirectoryTree? {
        // A commit is whole when its directory has the list of paths, because an unpack writes the
        // list last and a deletion removes it first.
        let directory = directory(repo: repo, oid: oid)
        var isDirectory: ObjCBool = false
        let hasList = FileManager.default.fileExists(atPath: directory.appending(path: "paths").path, isDirectory: &isDirectory)
        guard hasList, !isDirectory.boolValue else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: directory.path)
        return Self.tree(in: directory)
    }

    /// Returns the progress of a commit's download or unpack. Returns nil when the cache isn't
    /// downloading or unpacking the commit, and before the first bytes of its archive arrive.
    public nonisolated func progress(repo: RepoID, oid: String) -> ArchiveProgress? {
        let directory = directory(repo: repo, oid: oid)
        return progress.withLock { $0[directory] }
    }

    /// Returns a commit's files. It downloads and unpacks the commit's archive first, unless the
    /// cache already has the commit. Concurrent calls for one commit share one download. The
    /// download continues when the caller's task is cancelled, so the next call finds the commit.
    /// Only `cancelDownloads(repo:pullRequestNumber:except:)` stops it.
    ///
    /// - Parameter pullRequestNumber: The pull request that needs the commit.
    /// - Throws: One of these errors:
    ///   - The download's error.
    ///   - `ArchiveError.unsafeEntry` for an archive with an entry outside its folder.
    ///   - A file error when the archive can't be unpacked.
    ///   - `CancellationError` when `cancelDownloads` stops the download.
    public func ensureCommit(repo: RepoID, pullRequestNumber: Int, oid: String) async throws -> DirectoryTree {
        let directory = directory(repo: repo, oid: oid)
        // A cancelled download and its replacement would unpack into the same directory, so wait for the cancelled one to stop.
        while let current = running[directory], current.task.isCancelled {
            _ = try? await current.task.value
            // This call can resume before the call that started the task has removed it from `running`.
            // Awaiting a finished task doesn't suspend, so without this removal the loop would never end.
            if running[directory]?.task == current.task { running[directory] = nil }
        }
        if let tree = tree(repo: repo, oid: oid) { return tree }
        if let current = running[directory] {
            running[directory]?.pullRequests.insert(pullRequestNumber)
            return try await current.task.value
        }

        let (download, progress) = (download, progress)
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
        running[directory] = Running(repository: repo, task: task, pullRequests: [pullRequestNumber])
        // A call that waited for this task may have removed it and started the next one.
        defer { if running[directory]?.task == task { running[directory] = nil } }
        return try await task.value
    }

    /// Stops the downloads of a pull request's earlier head commits, except for commits that
    /// another pull request also needs.
    ///
    /// - Parameter oid: The pull request's current head commit, whose download continues.
    public func cancelDownloads(repo: RepoID, pullRequestNumber: Int, except oid: String) {
        let current = directory(repo: repo, oid: oid)
        for (directory, download) in running where download.repository == repo && directory != current {
            guard download.pullRequests.contains(pullRequestNumber) else { continue }
            running[directory]?.pullRequests.remove(pullRequestNumber)
            if download.pullRequests.count == 1 { download.task.cancel() }
        }
    }

    /// Deletes the commits that were last used 7 or more days ago.
    public func removeExpired() {
        let files = FileManager.default
        // Returns an empty array when the directory doesn't exist, as before the first download.
        func children(of directory: URL) -> [URL] {
            (try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        }
        for directory in children(of: root).flatMap(children).flatMap(children) {
            guard let lastUsed = try? directory.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  isExpired(lastUsed: lastUsed, now: now())
            else { continue }
            // Remove the list of paths first. `tree(repo:oid:)` then returns nil for this commit even
            // if the app stops before the next line deletes the rest of the directory.
            try? files.removeItem(at: directory.appending(path: "paths"))
            try? files.removeItem(at: directory)
        }
    }

    private nonisolated func directory(repo: RepoID, oid: String) -> URL {
        root.appending(path: "\(repo.owner.lowercased())/\(repo.name.lowercased())/\(oid)", directoryHint: .isDirectory)
    }

    /// Returns the tree for a commit's directory. The tree reads the commit's files from `files`
    /// and the list of their paths from `paths`.
    private static func tree(in directory: URL) -> DirectoryTree {
        DirectoryTree(directory: directory.appending(path: "files", directoryHint: .isDirectory), pathList: directory.appending(path: "paths"))
    }

    /// Unpacks a zip archive's files into `directory` and writes the list of their paths there.
    ///
    /// The files unpack into a temporary directory that is renamed at the end, so `directory`
    /// exists only when it has every file. If the unpack fails or its task is cancelled,
    /// `unpack` deletes the temporary directory.
    ///
    /// - Parameter progress: A closure that `unpack` calls before it unpacks each file. Its
    ///   arguments are the number of files unpacked so far and the number of files in the archive.
    static func unpack(_ archive: URL, to directory: URL, progress: (Int, Int) -> Void = { _, _ in }) throws {
        let files = FileManager.default
        let partial = directory.deletingLastPathComponent().appending(path: "\(directory.lastPathComponent).partial", directoryHint: .isDirectory)
        // Delete the files that remain if the app stopped during an earlier unpack.
        try? files.removeItem(at: partial)
        defer { try? files.removeItem(at: partial) }
        let unpacked = tree(in: partial)
        try files.createDirectory(at: unpacked.directory, withIntermediateDirectories: true)

        let zip = try Archive(url: archive, accessMode: .read)
        // A symbolic link is skipped, so no later entry can be written through one to a place outside the directory.
        let entries = zip.filter { $0.type == .file }
        var paths: [String] = []
        var parents: Set<URL> = []
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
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
    }
}

/// Returns true when a commit was last used 7 or more days ago.
func isExpired(lastUsed: Date, now: Date) -> Bool {
    now.timeIntervalSince(lastUsed) >= 7 * 24 * 60 * 60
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
