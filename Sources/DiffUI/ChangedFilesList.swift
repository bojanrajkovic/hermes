#if os(iOS)
import DiffKit
import HermesUI
import SwiftUI

/// The sheet that lists a pull request's changed files, so the user can jump to one. The list is
/// flat, in the diff's order. Each row shows the file's change, name, directory, line counts, and
/// how many comments and pending comments its diff has. A tap on a row closes the sheet and scrolls
/// the diff to the file, and the circle at the end of a row marks the file as viewed on GitHub.
struct ChangedFilesList: View {
    let files: ChangedFiles
    @State private var filter = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let shown = files.model.files.filter { pathMatches($0.diff.path, filter: filter) }
        NavigationStack {
            List(shown) { file in
                HStack(spacing: 0) {
                    Button {
                        files.jump(to: file)
                        dismiss()
                    } label: {
                        FileRow(file: file, files: files)
                    }
                    .tint(.primary)
                    ViewedButton(file: file, model: files.model).font(Theme.Fonts.detailTitle)
                }
                // A list row whose two buttons have the default style runs both actions on any tap. With the borderless style, each tap goes to the button under it.
                .buttonStyle(.borderless)
            }
            .listStyle(.plain)
            .overlay {
                if shown.isEmpty { ContentUnavailableView.search(text: filter) }
            }
            .navigationTitle("Jump to File")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: "Filter files")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .viewedError(of: files.model)
    }
}

/// A file's change, name, directory, line counts, and comment counts. A row of the file list and
/// a file's header in the diff both show it.
struct FileRow: View {
    let file: FileModel
    let files: ChangedFiles
    /// Whether the line counts go under the name. In a header, the buttons fill the space at the
    /// end.
    var showsCountsBelow = false

    var body: some View {
        let path = nameAndDirectory(of: file.diff.path)
        let layout = files.model.review?.layout
        let comments = layout?.comments(in: file.id) ?? []
        let draftCount = layout?.draftCount(in: file.id) ?? 0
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
                // `path.directory` is nil for a file at the repository's root.
                if path.directory != nil || showsCountsBelow {
                    HStack(spacing: Theme.rowMetaSpacing) {
                        if let directory = path.directory {
                            Text(verbatim: directory).lineLimit(1).truncationMode(.head)
                            if showsCountsBelow { Text(verbatim: "·") }
                        }
                        if showsCountsBelow { counts }
                    }
                    .font(Theme.Fonts.rowMeta)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if !comments.isEmpty { CommentCount(count: comments.count, hasNew: comments.contains(where: files.isNew)) }
            if draftCount > 0 {
                Badge("\(draftCount)", systemImage: "clock", tint: .orange)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(draftCount == 1 ? "1 pending comment" : "\(draftCount) pending comments")
            }
            if !showsCountsBelow { counts.font(Theme.Fonts.rowSummary) }
        }
        .contentShape(.rect)
    }
}

/// The circle that marks a file as viewed on GitHub, or takes the mark back. It is filled with
/// a checkmark while the file is viewed.
struct ViewedButton: View {
    let file: FileModel
    let model: DiffModel

    var body: some View {
        Button {
            model.setViewed(!file.isViewed, for: file)
        } label: {
            Image(systemName: file.isViewed ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(file.isViewed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .frame(minWidth: Theme.tapSize, minHeight: Theme.tapSize, alignment: .trailing)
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
        bottomNote(model.viewedError.map { "Couldn't mark as viewed: \($0)" })
    }

    /// Shows a short note in a bar at the bottom of this view. The caller clears the note.
    func bottomNote(_ text: String?) -> some View {
        safeAreaInset(edge: .bottom) {
            if let text {
                Label(text, systemImage: "exclamationmark.triangle.fill")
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
