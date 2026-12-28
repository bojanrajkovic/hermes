#if os(iOS)
import DiffKit
import HermesUI
import SwiftUI

/// The changed files of a pull request, as a flat list in the diff's order. Each row shows the
/// file's change, name, directory, line counts, and how many comments and pending comments its
/// diff has. A tap on a row opens the file's diff, and the circle at the end of a row marks the
/// file as viewed on GitHub. The Review button opens the sheet that submits the review.
public struct ChangedFilesList: View {
    @Bindable private var files: ChangedFiles
    private let isInListPane: Bool
    @State private var filter = ""
    @State private var isFinishingReview = false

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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("Review") { isFinishingReview = true }.fontWeight(.semibold) }
        }
        .sheet(isPresented: $isFinishingReview) { FinishReviewSheet(files: files) }
        .viewedError(of: model)
    }

    /// The width and height of a row's viewed button: the smallest tap target that Apple's guidelines allow.
    private static let viewedTapSize: CGFloat = 44

    private func list(_ shown: [FileModel]) -> some View {
        List(shown) { file in
            let layout = files.model.review?.layout
            let comments = layout?.comments(in: file.id) ?? []
            HStack(spacing: 0) {
                Button {
                    files.selection = file.id
                } label: {
                    FileRow(
                        file: file, commentCount: comments.count, hasNewComments: comments.contains(where: files.isNew),
                        draftCount: layout?.draftCount(in: file.id) ?? 0, isInListPane: isInListPane
                    )
                }
                .tint(.primary)
                ViewedButton(file: file, model: files.model, tapSize: Self.viewedTapSize).font(Theme.Fonts.detailTitle)
            }
            // A list row whose two buttons have the default style runs both actions on any tap. With the borderless style, each tap goes to the button under it.
            .buttonStyle(.borderless)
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
    let draftCount: Int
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
                // `path.directory` is nil for a file at the repository's root. The file's row is one line, or two in the
                // narrow pane, where the second line shows only the counts.
                if path.directory != nil || isInListPane {
                    HStack(spacing: Theme.rowMetaSpacing) {
                        if let directory = path.directory {
                            Text(verbatim: directory).lineLimit(1).truncationMode(.head)
                            if isInListPane { Text(verbatim: "·") }
                        }
                        // In the narrow pane, the counts go on the second line, because they don't fit beside the name.
                        if isInListPane { counts }
                    }
                    .font(Theme.Fonts.rowMeta)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if commentCount > 0 { CommentCount(count: commentCount, hasNew: hasNewComments) }
            if draftCount > 0 {
                Badge("\(draftCount)", systemImage: "clock", tint: .orange)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(draftCount == 1 ? "1 pending comment" : "\(draftCount) pending comments")
            }
            if !isInListPane { counts.font(Theme.Fonts.rowSummary) }
        }
        .contentShape(.rect)
    }
}

/// The circle that marks a file as viewed on GitHub, or takes the mark back. It is filled with
/// a checkmark while the file is viewed.
struct ViewedButton: View {
    let file: FileModel
    let model: DiffModel
    /// The minimum width and height of the button's tap target. Nil in a toolbar, which sizes its own buttons.
    var tapSize: CGFloat?

    var body: some View {
        Button {
            model.setViewed(!file.isViewed, for: file)
        } label: {
            Image(systemName: file.isViewed ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(file.isViewed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .frame(minWidth: tapSize, minHeight: tapSize, alignment: .trailing)
                .contentShape(.rect)
        }
        .accessibilityLabel("Viewed")
        .accessibilityValue(file.isViewed ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }
}

extension View {
    /// Shows why GitHub refused the last viewed mark, in a bar at the bottom of this view. The
    /// model clears the reason after a few seconds, because it already took the mark back.
    func viewedError(of model: DiffModel) -> some View {
        safeAreaInset(edge: .bottom) {
            if let error = model.viewedError {
                Label("Couldn't mark as viewed: \(error)", systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.Fonts.pageMeta)
                    .padding(Theme.cardPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.bar)
            }
        }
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
