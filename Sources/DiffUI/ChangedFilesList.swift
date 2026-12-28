#if os(iOS)
import DiffKit
import HermesUI
import SwiftUI

/// The changed files of a pull request, as a flat list in the diff's order. Each row shows the
/// file's change, name, directory, comment count, and line counts, and whether the user marked
/// the file as viewed on GitHub. A tap on a row opens the file's diff.
public struct ChangedFilesList: View {
    @Bindable private var files: ChangedFiles
    private let isInListPane: Bool
    @State private var filter = ""

    /// - Parameter isInListPane: True in the pane beside the diff. There the rows have less
    ///   room, and the row of the open file is highlighted.
    public init(files: ChangedFiles, isInListPane: Bool) {
        self.files = files
        self.isInListPane = isInListPane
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
                list(model.files.filter { pathMatches($0.diff.path, filter: filter) })
                    .navigationSubtitle(
                        Text("\(model.viewedCount) of \(model.files.count) viewed · +\(model.additions) −\(model.deletions)")
                    )
            }
        }
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: "Filter files")
    }

    private func list(_ shown: [FileModel]) -> some View {
        List(shown) { file in
            let comments = files.model.review?.layout.comments(in: file.id) ?? []
            Button {
                files.selection = file.id
            } label: {
                FileRow(
                    file: file, commentCount: comments.count, hasNewComments: comments.contains(where: files.isNew),
                    isInListPane: isInListPane
                )
            }
            .tint(.primary)
            // The open file's row stays highlighted while its diff is beside the list.
            .listRowBackground(isInListPane && files.selection == file.id ? Theme.openRowFill : nil)
        }
        .listStyle(.plain)
        // The pane beside the list always shows a diff, so the list pane opens the first file.
        .task(id: isInListPane) {
            if isInListPane { files.selectFirstFile() }
        }
        .overlay {
            if files.model.files.isEmpty {
                ContentUnavailableView("No Changed Files", systemImage: "doc.on.doc")
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: filter)
            }
        }
    }
}

private struct FileRow: View {
    let file: FileModel
    let commentCount: Int
    let hasNewComments: Bool
    let isInListPane: Bool

    var body: some View {
        let path = nameAndDirectory(of: file.diff.path)
        let counts = ChangeCounts(additions: file.diff.additions, deletions: file.diff.deletions)
        HStack(spacing: Theme.rowGlyphSpacing) {
            ChangeIcon(change: file.diff.change).font(Theme.Fonts.paneHeading)
            VStack(alignment: .leading, spacing: Theme.rowVerticalPadding) {
                Text(verbatim: path.name)
                    .font(Theme.Fonts.rowTitle)
                    // A viewed file's name is dimmed, as its row is on github.com.
                    .foregroundStyle(file.isViewed ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: Theme.rowMetaSpacing) {
                    Text(verbatim: path.directory ?? "Repository root").lineLimit(1).truncationMode(.head)
                    // In the narrow pane, the counts go on the second line, because they don't fit beside the name.
                    if isInListPane {
                        Text(verbatim: "·")
                        counts
                    }
                }
                .font(Theme.Fonts.rowMeta)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if commentCount > 0 { CommentCount(count: commentCount, hasNew: hasNewComments) }
            if !isInListPane { counts.font(Theme.Fonts.rowSummary) }
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.secondary)
                .opacity(file.isViewed ? 1 : 0)
                .accessibilityLabel("Viewed")
                .accessibilityHidden(!file.isViewed)
        }
        .contentShape(.rect)
    }
}

/// How many review comments a file's diff shows, with a dot when one was added since the
/// user's last visit.
private struct CommentCount: View {
    let count: Int
    let hasNew: Bool

    var body: some View {
        let label = count == 1 ? "1 comment" : "\(count) comments"
        Badge("\(count)", systemImage: "bubble.left.fill", tint: .accentColor)
            .overlay(alignment: .topTrailing) {
                if hasNew { Circle().fill(.red).frame(width: Self.dotSize, height: Self.dotSize) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(hasNew ? "\(label), with new comments" : label)
    }

    private static let dotSize: CGFloat = 7
}

/// Why the diff didn't load, with a button that loads it again.
struct DiffLoadError: View {
    let message: String
    let model: DiffModel

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't Load the Diff", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") { Task { await model.reload() } }
        }
    }
}
#endif
