#if os(iOS)
import DiffKit
import GitHubKit
import HermesUI
import MarkdownUI
import SwiftUI

/// The diffs of a pull request's changed files in one scroll, in the unified or the side-by-side
/// layout. Each file has a header that sticks to the top while the file's rows scroll. A tap on
/// the header collapses or expands the file, and a file that is marked as viewed collapses.
///
/// A line that has comments shows a badge with their count, and a tap on the line shows them in
/// a sheet. A long press on a line starts a comment. A tap on an identifier looks up its
/// definition, which `DefinitionSheet` shows. A hunk's row has buttons that show the lines that
/// the diff leaves out.
///
/// The line under the title says how many files are viewed. The navigation bar has three buttons.
/// The first one switches the layout. Jump to File lists the files, and Review opens the sheet
/// that submits the review.
public struct FilesDiffView: View {
    @Bindable private var files: ChangedFiles
    @State private var isFinishingReview = false
    /// The code font follows the system's text size. Reading the size here makes SwiftUI rebuild
    /// the diff when the size changes.
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// A folding phone has a narrow screen and a wide one, so each has its own layout.
    @AppStorage(DiffDefaults.narrowLayoutKey) private var narrowLayout = DiffLayout.unified
    @AppStorage(DiffDefaults.wideLayoutKey) private var wideLayout = DiffLayout.split

    public init(files: ChangedFiles) {
        self.files = files
    }

    private var isWide: Bool { sizeClass == .regular }
    private var layout: DiffLayout { isWide ? wideLayout : narrowLayout }

    public var body: some View {
        let model = files.model
        Group {
            switch model.phase {
            case .loading:
                ProgressView("Loading…")
                    // The bar with the download's progress stays under the title.
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                DiffLoadError(message: message, model: model)
            case .loaded where model.files.isEmpty:
                ContentUnavailableView("No Changed Files", systemImage: "doc.on.doc")
            case .loaded:
                VStack(spacing: 0) {
                    if let review = model.review, review.reanchoring != nil { MoveDraftBar(review: review) }
                    diff
                }
                .navigationSubtitle(Text(verbatim: viewedSummary(
                    viewed: model.viewedCount, of: model.files.count, additions: model.additions, deletions: model.deletions
                )))
            }
        }
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                // The button's title is its accessibility label.
                Button(
                    layout == .unified ? "Show Side by Side" : "Show Unified",
                    systemImage: layout == .unified ? "rectangle.split.2x1" : "rectangle.grid.1x2"
                ) {
                    let new: DiffLayout = layout == .unified ? .split : .unified
                    if isWide { wideLayout = new } else { narrowLayout = new }
                }
                Button("Jump to File", systemImage: "list.bullet") {
                    // A page shows one sheet at a time.
                    files.showsDefinition = false
                    files.showsFileList = true
                }
                .disabled(model.files.isEmpty)
                Button("Review") {
                    files.showsDefinition = false
                    isFinishingReview = true
                }
                .fontWeight(.semibold)
            }
        }
        // By default, a folded iPhone hides the bar during a scroll, which would also hide the line
        // with the viewed count.
        .toolbarMinimizationBehavior(.never, for: .navigationBar)
        .sheet(isPresented: $files.showsFileList) { ChangedFilesList(files: files) }
        .sheet(isPresented: $isFinishingReview) { FinishReviewSheet(files: files) }
        .viewedError(of: model)
        .commentEditor(in: files, isActive: !isCovered)
        .definitionSheet(in: files, isActive: !isCovered)
        .navigationDestination(item: files.openedFile(at: 0)) { FileContentView(files: files, opened: $0, depth: 0) }
        .navigationDestination(isPresented: Binding { files.renderedFile != nil } set: { if !$0 { files.renderedFile = nil } }) {
            if let file = files.renderedFile { RenderedFilePage(file: file, files: files) }
        }
        .onChange(of: layout, initial: true) { model.layout = layout }
        // When the archive is ready, reads the files that couldn't be read before.
        .onChange(of: files.archive == .ready) { model.loadNearFiles() }
    }

    /// Whether a whole-file page or a rendered file's page is over the diff.
    private var isCovered: Bool { !files.openedFiles.isEmpty || files.renderedFile != nil }

    private var diff: some View {
        let model = files.model
        let review = model.review
        _ = typeSize
        let content = DiffCollectionContent(
            sections: diffSections(
                files: model.files, review: review?.layout, expanded: review?.expandedThreads ?? [], writing: review?.writingLine,
                isNew: files.isNew
            ),
            layout: model.layout, isWide: isWide, headerHeight: FileHeader.height, mark: files.mark, hasSheet: files.showsDefinition && !isCovered,
            selectionFile: review?.selection?.file, selection: review?.selection?.lines ?? [], request: model.scroll.request
        )
        return DiffCollectionView(content: content, files: files)
            // The rows scroll under the tab bar, and UIKit insets the collection view's content for
            // it. The rows stop at the navigation bar, because its background is clear and the rows
            // would show behind the line with the viewed count.
            .ignoresSafeArea(.container, edges: .bottom)
    }
}

/// The bar that shows above the diff or a whole-file page while the user moves an outdated draft. The next
/// long press on a line of the diff moves the draft to that line.
struct MoveDraftBar: View {
    let review: ReviewModel

    var body: some View {
        HStack(spacing: Theme.rowGlyphSpacing) {
            Label("Touch and hold a line to move the comment there.", systemImage: "arrow.turn.down.right")
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Cancel") { review.reanchoring = nil }
        }
        .font(Theme.Fonts.pageMeta)
        .padding(.horizontal, Theme.detailInset)
        .frame(minHeight: Theme.tapSize)
        .background(.bar)
    }
}

/// The header of a file in the diff: the file's row from the file list, the circle that marks the
/// file as viewed, and a menu. A tap on the row collapses the file to its header, or expands it.
struct FileHeader: View {
    let file: FileModel
    let files: ChangedFiles

    /// The header's height, which the diff's layout needs before it builds the header. It is the
    /// height of the row's two lines of text and the padding above and below them.
    static var height: CGFloat {
        let size = UIApplication.shared.preferredContentSizeCategory
        let shown = UITraitCollection(preferredContentSizeCategory: size.isAccessibilityCategory ? .extraExtraExtraLarge : size)
        let text = [UIFont.TextStyle.body, .caption1].reduce(0) {
            $0 + UIFont.preferredFont(forTextStyle: $1, compatibleWith: shown).lineHeight
        }
        return max(text + Theme.rowVerticalPadding + 2 * DiffMetrics.headerPaddingVertical, Theme.tapSize).rounded(.up)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                file.isCollapsed.toggle()
            } label: {
                FileRow(file: file, files: files, showsCountsBelow: true)
            }
            .tint(.primary)
            .accessibilityValue(file.isCollapsed ? "Collapsed" : "Expanded")
            .accessibilityAddTraits(.isHeader)

            ViewedButton(file: file, model: files.model).font(Theme.Fonts.detailTitle)
            Menu {
                Button("Open File", systemImage: "doc.text") { files.openFile(of: file) }
                    // A deleted file has no version at the head commit, and a binary file has no lines. If GitHub
                    // omitted the diff and sent line counts of 0, the file can be binary.
                    .disabled(file.diff.newPath == nil || (!file.diff.isText && file.diff.additions + file.diff.deletions == 0))
                if file.isMarkdown {
                    Button("Rendered", systemImage: "doc.richtext") { files.renderedFile = file }
                        .accessibilityHint("Shows the file as a page, with its changes marked")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: Theme.tapSize, height: Theme.tapSize)
                    .contentShape(.rect)
            }
            .accessibilityLabel("File Actions")
        }
        .buttonStyle(.borderless)
        .padding(.leading, DiffMetrics.headerPaddingHorizontal)
        // `DiffScrollLayout` sets the header's height.
        .frame(maxHeight: .infinity)
        .background(Color(.secondarySystemBackground))
        .overlay(alignment: .bottom) { Divider() }
        // At the accessibility sizes, the counts and the buttons don't fit beside the name.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// The page that shows a Markdown file's rendered diff.
private struct RenderedFilePage: View {
    let file: FileModel
    let files: ChangedFiles

    var body: some View {
        let path = nameAndDirectory(of: file.diff.path)
        RenderedFile(file: file, model: files.model)
            .navigationTitle(path.name)
            .navigationSubtitle(path.directory ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .lineComments(in: files)
    }
}

/// A Markdown file's diff as a rendered page: the new version, with the changes from the old
/// version marked on its blocks. A block has a badge for each commented line, and a tap on a
/// badge shows that line's comments in the sheet.
private struct RenderedFile: View {
    let file: FileModel
    let model: DiffModel

    var body: some View {
        switch file.markdown {
        case .loaded(let old, let new):
            // A comment starts with a long press on a line of the diff, so the page hides its "+" button.
            MarkdownDiffView(
                old: old, new: new, baseURL: model.baseURL(for: file.diff),
                commentMarkers: model.review?.layout.markers(for: file.id) ?? [:], onStartComment: nil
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
