import Foundation

/// The files under a directory on disk, such as an unpacked archive of a commit. It searches
/// the files itself, so it works where the app can't run `git`.
public struct DirectoryTree: SourceTree, Hashable {
    /// The tree's root directory.
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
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
        var matches: [GrepMatch] = []
        for path in try files(skipping: SourceTreeLimits.skippedDirectories) {
            // A file that can't be read has no matches, as for `git grep`.
            guard let data = try? Data(contentsOf: directory.appending(path: path), options: .mappedIfSafe) else { continue }
            let limit = SourceTreeLimits.matches - matches.count
            matches += data.withUnsafeBytes { wordMatches(of: word, in: $0, path: path, limit: limit) }
            if matches.count >= SourceTreeLimits.matches { break }
        }
        return matches
    }

    /// The paths of the regular files under the root, sorted. A symbolic link is not a regular file.
    ///
    /// - Parameter skipping: Names of directories to leave out, at any depth.
    /// - Throws: `CocoaError(.fileNoSuchFile)` when the root is gone, as after the cache
    ///   deleted the commit. A search then fails instead of finding nothing.
    private func files(skipping skipped: [String]) throws -> [String] {
        // The enumerator's URLs start with the root's real path, which differs from the root's
        // path when a symbolic link is on the way to it, as for `/var` on iOS.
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
/// does: the word starts at the start of a line or after a byte that isn't a letter, a digit,
/// or an underscore, and it ends the same way. A binary file, which has a NUL byte in its
/// first 8,000 bytes, has no matches.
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
    // The line that `counted` is on, and where the newlines have been counted up to.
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
        // A character is at most four bytes, so this decodes no more of a very long line than the match keeps.
        let kept = min(lineEnd, lineStart + SourceTreeLimits.lineLength * 4)
        let text = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[lineStart..<kept]), as: UTF8.self)
        matches.append(GrepMatch(path: path, line: line, text: String(text.prefix(SourceTreeLimits.lineLength))))
        offset = lineEnd + 1
    }
    return matches
}
