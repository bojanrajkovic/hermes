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
    /// Shows the editor of the comment being written, in a sheet. The modified view has its own cards for
    /// the threads and the pending comments. If GitHub wouldn't accept a comment on the chosen lines, a note at
    /// the bottom explains why.
    ///
    /// - Parameter isActive: False while a page covers this view, because the page shows the sheet instead.
    func commentEditor(in files: ChangedFiles, isActive: Bool = true) -> some View {
        modifier(ShowsLineSheet(files: files, isActive: isActive, showsComments: false))
            .modifier(ShowsNotice(review: isActive ? files.review : nil))
    }

    /// Shows the comments of the line that the review has focused, in a sheet. The rendered Markdown page
    /// uses this sheet in place of cards, because a card goes under a line of code and that page shows
    /// formatted text.
    func lineComments(in files: ChangedFiles) -> some View {
        modifier(ShowsLineSheet(files: files, isActive: true, showsComments: true))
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
}

private struct ShowsLineSheet: ViewModifier {
    let files: ChangedFiles
    let isActive: Bool
    /// Whether the sheet also lists the line's comments. If false, the sheet is open only while the user writes
    /// a comment.
    let showsComments: Bool

    func body(content: Content) -> some View {
        let review = files.review
        let shownLine = Binding {
            // A page shows one sheet at a time, so this sheet shows after the definition sheet has closed.
            files.showsDefinition || !isActive || (!showsComments && review?.isWritingOnFocusedLine != true) ? nil : review?.focusedLine
        } set: { line in
            guard line == nil else { return }
            review?.focusedLine = nil
            review?.dismissNotice()
            review?.closeUnchangedComposer()
        }
        content
            .sheet(item: shownLine) { line in
                if let review { LineCommentsSheet(files: files, review: review, line: line, showsComments: showsComments) }
            }
            // The user can tap or press a line while the definition sheet is open.
            .onChange(of: review?.focusedLine) { _, line in
                if line != nil { files.showsDefinition = false }
            }
            // A long press on a line can replace a comment that the user left unfinished on another line.
            .discardConfirmation(review, isActive: isActive && shownLine.wrappedValue == nil)
    }
}

/// Shows a note that explains why GitHub wouldn't accept a comment on the chosen lines, and hides it after
/// five seconds.
private struct ShowsNotice: ViewModifier {
    let review: ReviewModel?

    func body(content: Content) -> some View {
        content
            .bottomNote(review?.notice?.text)
            .task(id: review?.notice) {
                guard let notice = review?.notice else { return }
                AccessibilityNotification.Announcement(notice.text).post()
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { review?.dismissNotice() }
            }
    }
}

/// The sheet for one line. While the user writes a comment on the line, it shows only the editor, so the
/// keyboard doesn't cover the text. On a rendered Markdown page, it lists the line's threads and pending
/// comments when the user isn't writing.
private struct LineCommentsSheet: View {
    let files: ChangedFiles
    let review: ReviewModel
    let line: ReviewModel.LineRef
    /// Whether the sheet lists the line's comments when the user isn't writing. If false, the sheet is blank
    /// while it closes.
    let showsComments: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var detent = PresentationDetent.medium

    private var cards: [ReviewCard] { review.layout.cards(in: line.file, expanded: review.expandedThreads)[line.line] ?? [] }
    private var isWriting: Bool { review.composer != nil && review.writingLine == line }
    private var isEmpty: Bool { cards.isEmpty && !isWriting }

    var body: some View {
        NavigationStack {
            Group {
                if isWriting { CommentEditor(review: review, baseURL: files.baseURL) } else if showsComments { comments }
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
                ForEach(cards) { ReviewCardContent(card: $0, files: files, review: review) }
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
