#if os(iOS)
import GitHubKit
import HermesUI
import SwiftUI

/// The sheet that submits the user's review: a summary, a verdict, and the Submit button. It
/// says how many pending comments the review sends, and lists the drafts that the review
/// leaves out.
///
/// The review sends only the pending comments whose lines are in the pull request's diff, so
/// the diff must be loaded. Run `ChangedFiles.run()` while the sheet is open, unless the files
/// are on screen.
public struct FinishReviewSheet: View {
    private let files: ChangedFiles
    private let onMove: () -> Void
    @State private var event = ReviewSubmission.Event.comment
    /// True from the tap on Submit until the review is sent and the threads have loaded again.
    @State private var isSubmitting = false
    @Environment(\.dismiss) private var dismiss

    /// - Parameter onMove: Called after the user chooses an outdated draft to move and the sheet
    ///   starts to close. The user picks the new line in the diff, so a page that doesn't show the diff opens
    ///   the diff in this closure.
    public init(files: ChangedFiles, onMove: @escaping () -> Void = {}) {
        self.files = files
        self.onMove = onMove
    }

    public var body: some View {
        NavigationStack {
            Group {
                if let review = files.review { form(review) }
            }
            .navigationTitle("Finish Your Review")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func form(_ review: ReviewModel) -> some View {
        @Bindable var review = review
        return Form {
            Section {
                TextEditor(text: $review.summary)
                    .frame(minHeight: Theme.composerMinHeight)
                    .accessibilityLabel("Review summary")
                    .placeholder("Leave a summary (Markdown)", isShown: review.summary.isEmpty)
            }

            Section {
                option(.comment, "Comment", "bubble.left", "Send feedback without a verdict.", review)
                option(.approve, "Approve", "checkmark.circle", "Send feedback and approve merging.", review)
                option(
                    .requestChanges, "Request Changes", "exclamationmark.octagon",
                    "Send feedback that must be addressed before merging.", review
                )
            } footer: {
                if review.isOwnPullRequest { Text("You can't approve or request changes on your own pull request.") }
            }

            Section {
                status(review)
            } footer: {
                if case .failed = review.submission { Text("Nothing was sent. Your comments are still pending.") }
            }

            // Before the diff loads, the layout can't find a line for any pending comment, so these lists would show all of them.
            if files.model.phase == .loaded {
                let layout = review.layout
                // These replies aren't on a line of the diff, so the user reads and deletes them here.
                drafts(
                    layout.offDiffThreads.flatMap { thread in (layout.replies[thread.id] ?? []).map { ("Reply to a thread on \(thread.path)", $0) } },
                    header: "Replies to Threads Outside the Diff",
                    footer: "These replies are on threads that are no longer on a line of the diff. The review still sends the replies.",
                    review
                )
                drafts(
                    layout.outdatedDrafts.map { draft in
                        (draft.anchor.map { "\($0.path), \(lineRangeLabel($0))" } ?? "Reply to a thread that no longer exists", draft)
                    },
                    header: "Outdated Drafts",
                    footer: "These comments are on lines that are no longer in the diff, so the review doesn't send them. To send a comment, move it to a line of the diff.",
                    review
                )
            }
        }
        .onDisappear { review.forgetFailedSubmission() }
        // On a folded phone the keyboard covers the verdicts, so a drag on the form dismisses the keyboard.
        .scrollDismissesKeyboard(.interactively)
        .disabled(isSubmitting)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isSubmitting) }
            ToolbarItem(placement: .confirmationAction) {
                if isSubmitting {
                    ProgressView()
                } else {
                    Button("Submit") {
                        isSubmitting = true
                        Task {
                            if await review.submit(event) { dismiss() }
                            isSubmitting = false
                        }
                    }
                    .disabled(!review.canSubmit(event))
                }
            }
        }
        // A sheet that closes during the request would hide a failure.
        .interactiveDismissDisabled(isSubmitting)
    }

    /// Builds a section of pending comments that aren't on a line of the diff, each under a
    /// caption that says where the comment belongs. The section shows only when `drafts` has a comment.
    @ViewBuilder
    private func drafts(_ drafts: [(caption: String, draft: DraftComment)], header: String, footer: String, _ review: ReviewModel) -> some View {
        if !drafts.isEmpty {
            Section {
                ForEach(drafts, id: \.draft.id) { caption, draft in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: caption)
                            .font(Theme.Fonts.chip)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        PendingComment(draft: draft, review: review, baseURL: files.baseURL, canEdit: false)
                            .padding(.horizontal, -Theme.cardPadding)
                        // A reply has no anchor, because it belongs to its thread.
                        if draft.anchor != nil {
                            Button("Move to a Line…", systemImage: "arrow.turn.down.right") {
                                review.reanchoring = draft.id
                                dismiss()
                                onMove()
                            }
                            // Without a style, a tap anywhere on the form's row presses the button.
                            .buttonStyle(.borderless)
                        }
                    }
                }
            } header: {
                Text(header)
            } footer: {
                Text(footer)
            }
        }
    }

    /// Shows what a submission sends and what stops it: a diff that is still loading or failed
    /// to load, and the error of the last submission.
    @ViewBuilder
    private func status(_ review: ReviewModel) -> some View {
        let sending = review.layout.submittable.count
        switch files.model.phase {
        case .loading:
            HStack(spacing: Theme.rowGlyphSpacing) {
                ProgressView()
                Text("Loading the diff…").foregroundStyle(.secondary)
            }
        case .failed(let message):
            Label("Couldn't load the diff: \(message)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case .loaded:
            Label(
                sending == 0 ? "No pending comments." : "^[\(sending) pending comment](inflect: true) will be posted.",
                systemImage: "clock"
            )
            .foregroundStyle(.secondary)
        }
        if let error = review.threadsError {
            Label("Couldn't load the pull request: \(error)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
        if case .failed(let message) = review.submission {
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }

    private func option(
        _ value: ReviewSubmission.Event, _ title: String, _ symbol: String, _ detail: String, _ review: ReviewModel
    ) -> some View {
        let isDisabled = value != .comment && review.isOwnPullRequest
        return Button {
            event = value
        } label: {
            HStack(spacing: Theme.cardPadding) {
                Image(systemName: symbol).foregroundStyle(.tint).frame(width: Self.symbolWidth)
                VStack(alignment: .leading, spacing: Theme.rowVerticalPadding) {
                    Text(title).foregroundStyle(.primary)
                    // A form limits a button's label to one line, and the longest detail is wider than a folded phone.
                    Text(detail).font(Theme.Fonts.pageMeta).foregroundStyle(.secondary).lineLimit(nil)
                }
                Spacer(minLength: 0)
                if event == value { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
            }
            .contentShape(.rect)
        }
        // A plain button keeps the title in the label color; the default style tints the whole row.
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
        .accessibilityAddTraits(event == value ? .isSelected : [])
    }

    /// One width for the three verdict symbols, so the titles line up.
    private static let symbolWidth: CGFloat = 24
}
#endif
