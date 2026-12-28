#if os(iOS)
import DiffKit
import GitHubKit
import HermesUI
import MarkdownUI
import SwiftUI

/// The diff of the file that is open in `files`, in the unified layout. A line that has
/// comments shows a badge with their count, and a tap on the line shows them in a sheet. A long
/// press on a line starts a comment. A tap on an identifier looks up its definition, which
/// `DefinitionSheet` shows.
///
/// A hunk's row has buttons that show the lines that the diff leaves out. The navigation bar
/// has a button that marks the file as viewed and a button that opens the whole file. For a
/// Markdown file, it also has a button that shows the file's rendered diff in place of its lines.
public struct FileDiffView: View {
    private let files: ChangedFiles
    /// The code font follows the system's text size. Reading the size here makes SwiftUI rebuild
    /// the diff when the size changes.
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(files: ChangedFiles) {
        self.files = files
    }

    public var body: some View {
        let model = files.model
        Group {
            switch model.phase {
            case .loading:
                ProgressView("Loading…")
            case .failed(let message):
                DiffLoadError(message: message, model: model)
            case .loaded:
                if let file = files.selectedFile {
                    diff(of: file)
                } else {
                    // A reload can remove the open file from the diff.
                    ContentUnavailableView("No File Selected", systemImage: "doc.text")
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: Bindable(files).openedFile) { FileContentView(files: files, opened: $0) }
    }

    private func diff(of file: FileModel) -> some View {
        let model = files.model
        let path = nameAndDirectory(of: file.diff.path)
        let position = (model.files.firstIndex { $0 === file } ?? 0) + 1
        let summary = "\(position) of \(model.files.count) · +\(file.diff.additions) −\(file.diff.deletions)"

        return Group {
            if file.showsRendered {
                RenderedFile(file: file, model: model)
                    // Each file has its own page, which starts at the top.
                    .id(file.id)
            } else {
                lines(of: file)
            }
        }
        .navigationTitle(path.name)
        .navigationSubtitle(path.directory.map { "\($0) · \(summary)" } ?? summary)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if file.isMarkdown {
                    Toggle("Rendered", systemImage: "doc.richtext", isOn: Binding {
                        file.showsRendered
                    } set: {
                        model.setRendered($0, for: file)
                    })
                    .accessibilityHint("Shows the file as a page, with its changes marked")
                }
                Button("Open File", systemImage: "doc.text") { files.openFile(of: file) }
                    // A deleted file has no version at the head commit, and a binary file has no lines.
                    .disabled(file.diff.newPath == nil || file.diff.content == .binary)
                ViewedButton(file: file, model: model)
            }
        }
        .viewedError(of: model)
        .lineComments(of: file, in: files)
        // Reads the file's hidden lines when its diff opens and when a new head commit replaces
        // the diff. After a failed read, the task reads again when the archive is ready.
        .task(id: HiddenLinesKey(file: file.id, wantsRegions: file.wantsRegions, hasArchive: files.archive == .ready)) {
            await model.loadRegions(of: file)
        }
    }

    private func lines(of file: FileModel) -> some View {
        let model = files.model
        let review = model.review
        let layout = review?.layout
        _ = typeSize
        let content = DiffCollectionContent(
            path: file.diff.path, rows: file.rows, digits: file.gutterDigits, metrics: DiffMetrics(),
            items: layout?.lines[file.id] ?? [:], badges: layout?.badges(writing: review?.writingLine)[file.id] ?? [:],
            newLines: layout?.lines(in: file.id, withCommentWhere: files.isNew) ?? [], mark: files.mark,
            hasSheet: files.showsDefinition,
            selection: review?.selection.flatMap { $0.file == file.id ? $0.lines : nil } ?? []
        )
        return DiffCollectionView(
            content: content, firstRow: files.topRows[file.id], topRowChanged: { [files] in files.topRows[file.id] = $0 },
            loadLargeDiff: { model.showLargeDiff(file) }, review: review,
            lookUp: { [files] name, mark in files.lookUp(name, at: mark, in: file.diff.path) },
            expand: { region, amount in file.expand(region: region, amount) }
        )
        // The rows scroll under the navigation bar and the tab bar. UIKit insets the collection view's content for both bars.
        .ignoresSafeArea(.container, edges: .vertical)
        // Each file has its own collection view, which starts at the file's last scroll position.
        // "Show in Diff" also makes a new collection view, which starts at the row that the button shows.
        .id("\(files.revealCount) \(file.id)")
    }
}

/// The diff reads a file's hidden lines again when one of these values changes.
private struct HiddenLinesKey: Hashable {
    let file: FileDiff.ID
    let wantsRegions: Bool
    let hasArchive: Bool
}

/// A Markdown file's diff as a rendered page: the new version, with the changes from the old
/// version marked on its blocks. A block with comments has a badge, and a tap on the badge
/// shows the comments of the block's first commented line in the sheet.
private struct RenderedFile: View {
    let file: FileModel
    let model: DiffModel

    var body: some View {
        switch file.markdown {
        case .loaded(let old, let new):
            // A comment starts with a long press on a line of the diff, so the page hides its "+" button.
            MarkdownDiffView(
                old: old, new: new, commentMarkers: model.review?.layout.markers(for: file.id) ?? [:], onStartComment: nil
            ) { line in
                if let row = file.diff.line(at: DiffPosition(side: .right, line: line)) {
                    model.review?.focusedLine = ReviewModel.LineRef(file: file.id, line: row.numbers)
                }
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't Render the File", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { model.setRendered(true, for: file) }
            }
        case .loading, nil:
            ProgressView("Rendering…")
        }
    }
}
#endif
