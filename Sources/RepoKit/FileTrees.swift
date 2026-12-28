import Foundation

/// The files under a directory on disk, such as an unpacked archive of a commit. It searches
/// the files itself, so it works where the app can't run `git`.
public struct DirectoryTree: SourceTree, Hashable {
    /// The tree's root directory.
    public let directory: URL
    /// The file that `savePaths` writes, which lists the tree's paths. A tree with a path list
    /// reads the list, because walking a large repository's directory takes seconds.
    let pathList: URL?

    public init(directory: URL, pathList: URL? = nil) {
        self.directory = directory
        self.pathList = pathList
    }

    public func readFile(_ path: String) async throws -> String {
        String(decoding: try Data(contentsOf: directory.appending(path: path)), as: UTF8.self)
    }

    public func listFiles() async throws -> [String] {
        try files(skipping: [])
    }

    public func grep(word: String) async throws -> [GrepMatch] {
        guard !word.isEmpty else { return [] }
        let word = Array(word.utf8)
        let paths = try files(skipping: SourceTreeLimits.skippedDirectories)
        // The search scans groups of files at the same time and joins the groups' matches in path
        // order, so it returns the same matches in the same order as a search of one file after another.
        let groups = stride(from: 0, to: paths.count, by: 64).map { paths[$0..<min($0 + 64, paths.count)] }

        let matches = await withTaskGroup(of: (Int, [GrepMatch]).self) { tasks in
            for (index, group) in groups.enumerated() {
                tasks.addTask { (index, matches(of: word, in: group)) }
            }
            var found = [[GrepMatch]?](repeating: nil, count: groups.count)
            // The matches of the groups before group `next`, which is the first that hasn't finished.
            var matches: [GrepMatch] = []
            var next = 0
            for await (index, group) in tasks {
                found[index] = group
                while next < found.count, let finished = found[next] {
                    matches += finished
                    next += 1
                }
                // Later groups can't add a match before these, so the search can stop.
                if matches.count >= SourceTreeLimits.matches {
                    tasks.cancelAll()
                    break
                }
            }
            return Array(matches.prefix(SourceTreeLimits.matches))
        }
        // A cancelled search stops early, so its matches are incomplete.
        try Task.checkCancellation()
        return matches
    }

    /// Searches files one after another, and stops at `SourceTreeLimits.matches` matches or
    /// when the task is cancelled.
    private func matches(of word: [UInt8], in paths: ArraySlice<String>) -> [GrepMatch] {
        var matches: [GrepMatch] = []
        for path in paths {
            if Task.isCancelled || matches.count >= SourceTreeLimits.matches { break }
            // Skip a file that can't be read, as `git grep` does.
            guard let data = try? Data(contentsOf: directory.appending(path: path), options: .mappedIfSafe) else { continue }
            let limit = SourceTreeLimits.matches - matches.count
            matches += data.withUnsafeBytes { wordMatches(of: word, in: $0, path: path, limit: limit) }
        }
        return matches
    }

    /// Writes the tree's paths to `pathList`, sorted. A path can't contain a NUL, so NULs separate the paths.
    func savePaths(_ paths: [String]) throws {
        guard let pathList else { return }
        try Data(paths.sorted().joined(separator: "\0").utf8).write(to: pathList)
    }

    /// Lists the paths of the regular files under the root, sorted. A symbolic link isn't a regular file.
    /// A tree with a path list reads the list, and a tree without one walks the directory.
    ///
    /// - Parameter skipping: Names of directories to leave out, at any depth.
    /// - Throws: A file error when the root or the path list no longer exists, such as after
    ///   the cache deletes the commit. A search then fails instead of finding nothing.
    private func files(skipping skipped: [String]) throws -> [String] {
        if let pathList {
            let paths = String(decoding: try Data(contentsOf: pathList), as: UTF8.self).split(separator: "\0")
            return paths.filter { path in
                skipped.isEmpty || !path.split(separator: "/").dropLast().contains { skipped.contains(String($0)) }
            }.map(String.init)
        }
        // The enumerator's URLs start with the root's real path. The real path differs from
        // `directory.path` when part of that path is a symbolic link, as `/var` is on iOS.
        guard let real = realpath(directory.path, nil) else { throw CocoaError(.fileNoSuchFile) }
        defer { free(real) }
        let root = String(cString: real)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(at: URL(filePath: root), includingPropertiesForKeys: keys) else {
            return []
        }
        var paths: [String] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if skipped.contains(url.lastPathComponent) { enumerator.skipDescendants() }
            } else if values?.isRegularFile == true, url.path.hasPrefix(root) {
                paths.append(String(url.path.dropFirst(root.count + 1)))
            }
        }
        return paths.sorted()
    }
}

/// Files held in memory, by path. The iOS app uses one for the lines that a pull request's
/// diff shows, which it can search before it has the repository's archive.
public struct MemoryTree: SourceTree, Hashable {
    /// Each file's text, by its path relative to the tree's root.
    public var files: [String: String]
    public var isPartial: Bool

    public init(files: [String: String], isPartial: Bool = false) {
        self.files = files
        self.isPartial = isPartial
    }

    public func readFile(_ path: String) async throws -> String {
        guard let text = files[path] else { throw CocoaError(.fileNoSuchFile) }
        return text
    }

    public func listFiles() async throws -> [String] {
        files.keys.sorted()
    }

    public func grep(word: String) async throws -> [GrepMatch] {
        guard !word.isEmpty else { return [] }
        let word = Array(word.utf8)
        var matches: [GrepMatch] = []
        for path in files.keys.sorted() where matches.count < SourceTreeLimits.matches {
            let limit = SourceTreeLimits.matches - matches.count
            matches += Array((files[path] ?? "").utf8).withUnsafeBytes { wordMatches(of: word, in: $0, path: path, limit: limit) }
        }
        return matches
    }
}

/// Finds the lines of a file that contain `word` as a whole word, as `git grep -w -F -I`
/// does. The bytes directly before and after a whole word aren't letters, digits, or
/// underscores. The function returns an empty array for a binary file, which is a file with a
/// NUL byte in its first 8,000 bytes.
///
/// - Parameters:
///   - word: The bytes to find. Not empty.
///   - bytes: The file's content.
///   - limit: The most matches to return.
/// - Returns: One match per matching line, in line order.
func wordMatches(of word: [UInt8], in bytes: UnsafeRawBufferPointer, path: String, limit: Int) -> [GrepMatch] {
    guard let base = bytes.baseAddress, bytes.count >= word.count, limit > 0 else { return [] }
    let count = bytes.count
    guard memchr(base, 0, min(count, 8_000)) == nil else { return [] }

    func isWordByte(_ offset: Int) -> Bool {
        guard offset >= 0, offset < count else { return false }
        let byte = bytes[offset]
        return byte == UInt8(ascii: "_") || (byte < 0x80 && (isalnum(Int32(byte)) != 0))
    }

    var matches: [GrepMatch] = []
    var offset = 0
    // `line` is the number of the line at offset `counted`. The newlines before `counted` are already counted.
    var line = 1
    var counted = 0
    while matches.count < limit, offset <= count - word.count,
          let found = memmem(base + offset, count - offset, word, word.count)
    {
        let start = base.distance(to: found)
        guard !isWordByte(start - 1), !isWordByte(start + word.count) else {
            offset = start + 1
            continue
        }
        var lineStart = start
        while lineStart > 0, bytes[lineStart - 1] != UInt8(ascii: "\n") { lineStart -= 1 }
        let lineEnd = memchr(base + start, Int32(UInt8(ascii: "\n")), count - start).map { base.distance(to: $0) } ?? count
        while counted < lineStart {
            if bytes[counted] == UInt8(ascii: "\n") { line += 1 }
            counted += 1
        }
        // A match keeps at most `lineLength` characters, and a character is at most four bytes, so
        // decoding `lineLength * 4` bytes of a very long line is enough.
        let kept = min(lineEnd, lineStart + SourceTreeLimits.lineLength * 4)
        let text = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[lineStart..<kept]), as: UTF8.self)
        matches.append(GrepMatch(path: path, line: line, text: String(text.prefix(SourceTreeLimits.lineLength))))
        offset = lineEnd + 1
    }
    return matches
}
