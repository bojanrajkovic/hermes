#if os(iOS)
import DiffKit
import GitHubKit
import HermesUI
import SwiftUI

/// The diff of the file that is open in `files`, in the unified layout. A line that has
/// comments shows a badge with their count, and a tap on the line shows them in a sheet. A long
/// press on a line starts a comment. A tap on an identifier looks up its definition, which
/// `DefinitionSheet` shows. The button in the navigation bar marks the file as viewed.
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
    }

    private func diff(of file: FileModel) -> some View {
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
        let path = nameAndDirectory(of: file.diff.path)
        let position = (model.files.firstIndex { $0 === file } ?? 0) + 1
        let summary = "\(position) of \(model.files.count) · +\(file.diff.additions) −\(file.diff.deletions)"

        return DiffCollectionView(
            content: content, firstRow: files.topRows[file.id], topRowChanged: { [files] in files.topRows[file.id] = $0 },
            loadLargeDiff: { model.showLargeDiff(file) }, review: review,
            lookUp: { [files] name, mark in files.lookUp(name, at: mark, in: file.diff.path) }
        )
        // The rows scroll under the navigation bar and the tab bar. UIKit insets the collection view's content for both bars.
        .ignoresSafeArea(.container, edges: .vertical)
        // Each file has its own collection view, which starts at the file's last scroll position.
        // "Show in Diff" also makes a new collection view, which starts at the row that the button shows.
        .id("\(files.revealCount) \(file.id)")
        .navigationTitle(path.name)
        .navigationSubtitle(path.directory.map { "\($0) · \(summary)" } ?? summary)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { ViewedButton(file: file, model: model) }
        }
        .viewedError(of: model)
        .lineComments(of: file, in: files)
    }
}
#endif
