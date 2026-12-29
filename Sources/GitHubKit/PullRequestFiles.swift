import Foundation

/// A changed file from GitHub's list of a pull request's files.
public struct PullRequestFile: Decodable, Sendable {
    enum Status: String, Decodable {
        case added, removed, modified, renamed, copied, changed, unchanged
    }

    let filename: String
    /// The path before a rename or a copy.
    var previousFilename: String?
    let status: Status
    /// The object ID of the file's content: the new content, or a removed file's old content.
    let sha: String?
    let additions: Int
    let deletions: Int
    /// The file's hunks, without the header lines above them. GitHub leaves `patch` out for a
    /// file with no changed lines, a binary file, and a diff that is too large.
    var patch: String?

    private enum CodingKeys: String, CodingKey {
        case filename, status, sha, additions, deletions, patch
        case previousFilename = "previous_filename"
    }
}

extension GitHubClient {
    /// Loads every file that a pull request changes, 30 to a request.
    ///
    /// GitHub sends at most about 20,000 lines of patches in one response. Files past that limit
    /// have no patch, and their line counts are 0. Thirty files rarely reach the limit, and 100
    /// often do.
    ///
    /// - Throws: `GitHubError.diffTooLarge` when the pull request changes 3,000 files or more.
    ///   GitHub lists only the first 3,000.
    public func pullRequestFiles(repository: RepositoryRef, number: Int) async throws -> [PullRequestFile] {
        let pageSize = 30
        var files: [PullRequestFile] = []
        for page in 1...(3_000 / pageSize) {
            let path = "/repos/\(repository.owner)/\(repository.name)/pulls/\(number)/files?per_page=\(pageSize)&page=\(page)"
            let next = try await retryingReads { try await self.get(path, as: [PullRequestFile].self) }
            files += next
            if next.count < pageSize { return files }
        }
        throw GitHubError.diffTooLarge
    }
}

extension PullRequestFile {
    /// Builds the unified diff of `files` in the format that `DiffKit` parses.
    ///
    /// The text differs from GitHub's own diff in two ways. It leaves out the mode and
    /// `index` lines, because the file list doesn't include file modes or the old object ID. When
    /// GitHub didn't send a file's patch, a `Diff omitted +<additions> -<deletions>` line replaces
    /// the hunks.
    public static func unifiedDiff(of files: [PullRequestFile]) -> String {
        files.map(\.diff).joined()
    }

    private var diff: String {
        let oldPath = previousFilename ?? filename
        let old = Self.quoted("a/\(oldPath)"), new = Self.quoted("b/\(filename)")
        var lines = ["diff --git \(old) \(new)"]
        if status == .renamed || status == .copied {
            let verb = status == .renamed ? "rename" : "copy"
            lines += ["\(verb) from \(Self.quoted(oldPath))", "\(verb) to \(Self.quoted(filename))"]
        }
        lines.append("--- \(status == .added ? "/dev/null" : old)")
        lines.append("+++ \(status == .removed ? "/dev/null" : new)")
        if let patch {
            lines.append(patch)
        } else if !hasNoChangedLines {
            lines.append("Diff omitted +\(additions) -\(deletions)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Whether the file has no changed lines, because it's empty or because it was renamed or
    /// copied without changes.
    ///
    /// shortcut: a renamed file past the 20,000-line limit of `pullRequestFiles` looks the same as
    /// one without changes. Request that file alone if a page of 30 files reaches the limit in practice.
    private var hasNoChangedLines: Bool {
        let emptyBlob = "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391"
        return additions + deletions == 0 && (sha == emptyBlob || status == .renamed || status == .copied)
    }

    /// If the path contains a character that would break a header line, quotes the path the way
    /// git does.
    private static func quoted(_ path: String) -> String {
        let escapes = [("\\", "\\\\"), ("\"", "\\\""), ("\n", "\\n"), ("\t", "\\t")]
        guard escapes.contains(where: { path.contains($0.0) }) else { return path }
        return "\"" + escapes.reduce(path) { $0.replacingOccurrences(of: $1.0, with: $1.1) } + "\""
    }
}
