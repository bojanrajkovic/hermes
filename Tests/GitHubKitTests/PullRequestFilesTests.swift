import DiffKit
import Foundation
import Testing
@testable import GitHubKit

/// Builds a diff from a file list and parses it with `DiffKit`.
@Suite struct PullRequestFilesTests {
    private static let patch = "@@ -1,2 +1,2 @@ heading\n same\n-old\n+new\n\\ No newline at end of file"

    private func file(
        _ status: PullRequestFile.Status, _ name: String = "a.txt", from previous: String? = nil, sha: String = "1234",
        additions: Int = 1, deletions: Int = 1, patch: String? = patch
    ) -> PullRequestFile {
        PullRequestFile(
            filename: name, previousFilename: previous, status: status, sha: sha,
            additions: additions, deletions: deletions, patch: patch
        )
    }

    private func parsed(_ files: PullRequestFile...) -> [FileDiff] {
        Diff(parsing: PullRequestFile.unifiedDiff(of: files)).files
    }

    @Test func theTextHasGitsHeaderLines() {
        let text = PullRequestFile.unifiedDiff(of: [
            file(.modified), file(.renamed, "new.txt", from: "old.txt", additions: 0, deletions: 0, patch: nil),
        ])
        #expect(text == """
            diff --git a/a.txt b/a.txt
            --- a/a.txt
            +++ b/a.txt
            \(Self.patch)
            diff --git a/old.txt b/new.txt
            rename from old.txt
            rename to new.txt
            --- a/old.txt
            +++ b/new.txt

            """)
    }

    @Test(arguments: [
        (PullRequestFile.Status.added, FileChange.added(path: "my file.txt")),
        (.removed, .deleted(path: "my file.txt")),
        (.modified, .modified(path: "my file.txt")),
        (.changed, .modified(path: "my file.txt")),
        (.renamed, .renamed(from: "old dir/a.txt", to: "my file.txt")),
        (.copied, .copied(from: "old dir/a.txt", to: "my file.txt")),
    ])
    func eachStatusParsesAsItsFileChangeWithAndWithoutAPatch(status: PullRequestFile.Status, change: FileChange) throws {
        let previous = status == .renamed || status == .copied ? "old dir/a.txt" : nil
        let files = parsed(
            file(status, "my file.txt", from: previous),
            file(status, "my file.txt", from: previous, additions: 2_141, deletions: 7, patch: nil)
        )
        #expect(files.map(\.change) == [change, change])

        let hunk = try #require(files[0].hunks.first)
        #expect(hunk.sectionHeading == "heading")
        #expect(hunk.lines.map(\.text) == ["same", "old", "new"])
        #expect(hunk.lines.last?.ending == LineEnding.none)

        #expect(files[1].content == .omitted)
        #expect((files[1].additions, files[1].deletions) == (2_141, 7))
    }

    @Test func aFileWithNoChangedLinesIsNotOmitted() {
        let empty = "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391"
        let files = parsed(
            file(.added, sha: empty, additions: 0, deletions: 0, patch: nil),
            file(.renamed, "b.txt", from: "c.txt", additions: 0, deletions: 0, patch: nil),
            // GitHub sends counts of 0 for a binary file.
            file(.modified, "logo.png", additions: 0, deletions: 0, patch: nil)
        )
        #expect(files.map(\.content) == [.text([]), .text([]), .omitted])
    }

    @Test(arguments: ["tab\there", "line\nbreak", #"quote"back\slash"#, "ünï.txt"])
    func aPathWithSpecialCharactersParsesUnchanged(path: String) {
        #expect(parsed(file(.renamed, path, from: "old \(path)")).map(\.change) == [.renamed(from: "old \(path)", to: path)])
        #expect(parsed(file(.modified, path)).map(\.path) == [path])
    }
}
