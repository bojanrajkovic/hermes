import DiffKit
import Foundation
import GitHubKit

extension ReviewLayout {
    /// Counts the pending comments that the diff of `file` shows: new threads on the file's
    /// lines, and replies to threads on those lines.
    func draftCount(in file: FileDiff.ID) -> Int {
        (lines[file] ?? [:]).values.reduce(0) { count, items in
            count + items.drafts.count + items.threads.reduce(0) { $0 + (replies[$1.id]?.count ?? 0) }
        }
    }
}

extension DiffLine.Numbers {
    /// "Line 25" for a line of the head version, and "Old Line 12" for a deleted line.
    var title: String {
        switch self {
        case .addition(let new), .context(_, let new): "Line \(new)"
        case .deletion(let old): "Old Line \(old)"
        }
    }
}

#if os(iOS)
extension ChangedFiles {
    /// The pull request's review: its threads, the user's pending comments, and the comment being written.
    var review: ReviewModel? { model.review }

    /// The pull request's page on github.com. Relative links in a comment resolve against it.
    var baseURL: URL? {
        if case .pullRequest(let pullRequest) = model.source { pullRequest.url } else { nil }
    }

    /// The number of comments in the user's pending review.
    public var pendingCount: Int { review?.pending.comments.count ?? 0 }

    /// Runs `action` after each review that the user submits, so the app can load the pull request again.
    public func onReviewSubmitted(_ action: @escaping @MainActor () -> Void) {
        review?.onSubmitted = action
    }

    /// Scrolls to the line that a thread is on, and shows the line's comments. It ignores a
    /// thread that isn't on a line of the diff.
    public func showComments(ofThread id: ReviewThread.ID) {
        guard let review, let line = review.layout.line(of: id) else { return }
        model.reveal(RowID(file: line.file, item: .line(line.line)))
        review.focusedLine = line
    }

    #if DEBUG
    /// Starts a reply to a thread and puts `text` in the editor, for the app's demo mode.
    public func startInventedReply(toThread id: ReviewThread.ID, text: String) {
        guard let review else { return }
        review.open(.reply(threadID: id))
        review.composer?.text = text
        showComments(ofThread: id)
    }

    /// Adds `inventedDrafts` to the pending review, unless the review already has comments.
    func addInventedDrafts() {
        guard let review, review.pending.comments.isEmpty else { return }
        for draft in inventedDrafts {
            guard let file = model.files.first(where: { $0.diff.path == draft.path }),
                  let line = file.diff.line(at: DiffPosition(side: .right, line: draft.line))
            else { continue }
            review.startComment(file: file.id, from: line, to: line)
            review.composer?.text = draft.body
            review.addComposerToReview()
        }
        // Starting a comment opens the sheet of its line, and the demo starts with that sheet closed.
        review.focusedLine = nil
    }
    #endif
}
#endif
