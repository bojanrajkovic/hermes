#if os(iOS)
import DiffKit
import GitHubKit
import HermesUI
import MarkdownUI
import SwiftUI

extension ReviewModel.LineRef: Identifiable {
    var id: Self { self }
}

extension View {
    /// Shows the comments of the line that the review has focused, in a sheet. A tap on a line's
    /// badge and a new comment both focus a line.
    ///
    /// - Parameter isActive: False while a page covers this view, because the page shows the sheet instead.
    func lineComments(in files: ChangedFiles, isActive: Bool = true) -> some View {
        modifier(ShowsLineComments(files: files, isActive: isActive))
    }

    /// Asks before the comment being written is discarded.
    ///
    /// - Parameter isActive: False while a sheet covers this view, because the sheet asks instead.
    fileprivate func discardConfirmation(_ review: ReviewModel?, isActive: Bool = true) -> some View {
        confirmationDialog(
            "Discard this comment?",
            isPresented: Binding { isActive && review?.discardRequest != nil } set: { if !$0 { review?.discardRequest = nil } },
            titleVisibility: .visible
        ) {
            Button("Discard Comment", role: .destructive) { review?.confirmDiscard() }
            Button("Keep Editing", role: .cancel) { review?.discardRequest = nil }
        } message: {
            Text("The text you wrote has not been added to your review.")
        }
    }

    /// Shows `text` over an empty text editor, where the editor's first character goes.
    func placeholder(_ text: String, isShown: Bool) -> some View {
        overlay(alignment: .topLeading) {
            if isShown {
                Text(text)
                    .foregroundStyle(.tertiary)
                    // The text view insets its first character 5 points from its leading edge and 8 from its top.
                    .padding(.leading, 5)
                    .padding(.top, 8)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Draws the view as a card, with a text field's background color and a hairline border.
    fileprivate func reviewCard() -> some View {
        background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Theme.cardCornerRadius))
            .clipShape(RoundedRectangle(cornerRadius: Theme.cardCornerRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardCornerRadius).strokeBorder(.separator))
    }
}

private struct ShowsLineComments: ViewModifier {
    let files: ChangedFiles
    let isActive: Bool

    func body(content: Content) -> some View {
        let review = files.review
        let shownLine = Binding {
            // A page shows one sheet at a time, so the comments show after the definition sheet has closed.
            files.showsDefinition || !isActive ? nil : review?.focusedLine
        } set: { line in
            guard line == nil else { return }
            review?.focusedLine = nil
            review?.dismissNotice()
        }
        content
            .sheet(item: shownLine) { line in
                if let review { LineCommentsSheet(files: files, review: review, line: line) }
            }
            // The user can tap or press a line while the definition sheet is open.
            .onChange(of: review?.focusedLine) { _, line in
                if line != nil { files.showsDefinition = false }
            }
            // A long press on a line can replace a comment that the user left unfinished on another line.
            .discardConfirmation(review, isActive: isActive && shownLine.wrappedValue == nil)
    }
}

/// The comments of one line of a diff: its threads, the user's pending comments, and the
/// comment being written. While the user writes a comment on the line, the sheet shows only
/// the editor, so the keyboard doesn't cover the text.
private struct LineCommentsSheet: View {
    let files: ChangedFiles
    let review: ReviewModel
    let line: ReviewModel.LineRef
    @Environment(\.dismiss) private var dismiss
    @State private var detent = PresentationDetent.medium

    private var items: LineItems? { review.layout.lines[line.file]?[line.line] }
    private var notice: String? { review.notice.flatMap { $0.file == line.file && $0.line == line.line ? $0.text : nil } }
    private var isWriting: Bool { review.composer != nil && review.writingLine == line }
    private var isEmpty: Bool { items == nil && notice == nil && !isWriting }

    var body: some View {
        NavigationStack {
            Group {
                if isWriting { CommentEditor(review: review, baseURL: files.baseURL) } else { comments }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .onChange(of: isWriting, initial: true) { if isWriting { detent = .large } }
        // The sheet is empty after the user cancels or deletes the only comment of a line.
        .onChange(of: isEmpty) { if isEmpty { dismiss() } }
        .discardConfirmation(review)
    }

    private var comments: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.cardPadding) {
                if let notice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .padding(Theme.cardPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .reviewCard()
                }
                ForEach(items?.threads ?? []) { thread in
                    ThreadComments(thread: thread, review: review, baseURL: files.baseURL, isNew: files.isNew)
                }
                ForEach(items?.drafts ?? []) { draft in
                    VStack(alignment: .leading, spacing: 0) {
                        if let anchor = draft.anchor, anchor.start != nil {
                            CardHeader { Text("Comment on \(lineRangeLabel(anchor))") }
                            Divider()
                        }
                        PendingComment(draft: draft, review: review, baseURL: files.baseURL)
                    }
                    .reviewCard()
                }
                // The button needs the line as the diff has it, because GitHub accepts a comment only on a line of the diff.
                let file = files.model.files.first { $0.id == line.file }
                if let diffLine = file?.diff.hunks.lazy.flatMap(\.lines).first(where: { $0.numbers == line.line }) {
                    // While the user moves an outdated draft, `startComment` moves the draft to this line.
                    Button(review.reanchoring == nil ? "Add Comment" : "Move Comment Here", systemImage: "plus.bubble") {
                        review.startComment(file: line.file, from: diffLine, to: diffLine)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding()
        }
        .navigationTitle(line.line.title)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}

/// The header line of a card, on the fill that the pull request page's cards use.
private struct CardHeader<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: Theme.rowMetaSpacing) { content }
            .font(Theme.Fonts.pageMeta)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Theme.cardPadding)
            .padding(.vertical, Theme.rowGlyphSpacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cardHeaderFill)
    }
}

/// One review thread: its comments, the user's pending replies, and the Reply button.
private struct ThreadComments: View {
    let thread: ReviewThread
    let review: ReviewModel
    let baseURL: URL?
    let isNew: (Comment) -> Bool

    var body: some View {
        let range = thread.anchor.flatMap { $0.start == nil ? nil : lineRangeLabel($0) }
        VStack(alignment: .leading, spacing: 0) {
            if range != nil || thread.isResolved {
                CardHeader {
                    if let range { Text("Comment on \(range)") }
                    if thread.isResolved { Badge("Resolved", systemImage: "checkmark", tint: .green) }
                }
                Divider()
            }
            ForEach(thread.comments) { comment in
                VStack(alignment: .leading, spacing: Theme.rowMetaSpacing) {
                    HStack(spacing: Theme.rowMetaSpacing) {
                        TimelineView(.periodic(from: .now, by: 60)) { _ in
                            let login = Text(comment.author?.login ?? "ghost").foregroundStyle(.primary).fontWeight(.semibold)
                            Text("\(login) commented \(comment.createdAt.formatted(.relative(presentation: .named)))")
                        }
                        .font(Theme.Fonts.pageMeta)
                        .foregroundStyle(.secondary)
                        if isNew(comment) { Badge("New", tint: .red) }
                        Spacer(minLength: 0)
                        ReactionButton(review.reactionSubject(comment))
                    }
                    MarkdownView(markdown: comment.body, baseURL: baseURL, sizing: .fitContent)
                    ReactionBar(review.reactionSubject(comment))
                }
                .padding(Theme.cardPadding)
                Divider()
            }
            ForEach(review.layout.replies[thread.id] ?? []) { draft in
                PendingComment(draft: draft, review: review, baseURL: baseURL)
                Divider()
            }
            Button {
                review.open(.reply(threadID: thread.id))
            } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.cardPadding)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Reply to thread")
        }
        .reviewCard()
    }
}

/// A comment in the pending review, with its Edit and Delete buttons.
struct PendingComment: View {
    let draft: DraftComment
    let review: ReviewModel
    let baseURL: URL?
    /// False for an outdated draft, because the editor opens on the comment's line and that line is no longer in the diff.
    var canEdit = true
    @State private var isConfirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.rowMetaSpacing) {
            HStack(spacing: Theme.rowGlyphSpacing) {
                Text("You").font(Theme.Fonts.pageMeta.weight(.semibold))
                Badge("Pending", systemImage: "clock", tint: .orange)
                Spacer(minLength: 0)
                if canEdit {
                    Button("Edit Comment", systemImage: "pencil") { review.open(.edit(draft: draft.id)) }
                }
                Button("Delete Comment", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            MarkdownView(markdown: draft.body, baseURL: baseURL, sizing: .fitContent)
        }
        .padding(Theme.cardPadding)
        .confirmationDialog("Delete this pending comment?", isPresented: $isConfirmingDelete, titleVisibility: .visible) {
            Button("Delete Comment", role: .destructive) { review.delete(draft.id) }
        } message: {
            Text("The comment has not been sent. Deleting it can't be undone.")
        }
    }
}

/// The Markdown editor for the comment being written. The review model stores the text and
/// saves it as the user types, so the text is still there after the sheet closes or the app quits.
private struct CommentEditor: View {
    let review: ReviewModel
    let baseURL: URL?

    private enum Mode { case write, preview }
    @State private var mode = Mode.write
    @FocusState private var isFocused: Bool

    private var text: String { review.composer?.text ?? "" }
    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var title: String {
        switch review.composer?.target {
        case .thread(_, _, let anchor):
            // "Lines 103 to 105". A longer title doesn't fit between the buttons on a folded phone.
            let label = lineRangeLabel(anchor)
            return label.prefix(1).uppercased() + label.dropFirst()
        case .reply: return "Reply"
        case .edit: return "Edit Comment"
        case nil: return ""
        }
    }

    private var isEdit: Bool { if case .edit = review.composer?.target { true } else { false } }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.rowGlyphSpacing) {
            Picker("Editor", selection: $mode) {
                Text("Write").tag(Mode.write)
                Text("Preview").tag(Mode.preview)
            }
            .pickerStyle(.segmented)
            switch mode {
            case .write:
                TextEditor(text: Binding { text } set: { review.composer?.text = $0 })
                    .focused($isFocused)
                    .accessibilityLabel("Comment")
                    .placeholder("Leave a comment", isShown: text.isEmpty)
            case .preview:
                ScrollView {
                    if isEmpty {
                        Text("Nothing to preview.").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        MarkdownView(markdown: text, baseURL: baseURL, sizing: .fitContent)
                    }
                }
            }
            Text("Markdown. The comment is sent when you finish your review.")
                .font(Theme.Fonts.pageMeta)
                .foregroundStyle(.secondary)
        }
        .padding()
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { review.cancelComposer() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(isEdit ? "Update" : "Add") { review.addComposerToReview() }.disabled(isEmpty)
            }
        }
        .onAppear { isFocused = true }
    }
}
#endif
