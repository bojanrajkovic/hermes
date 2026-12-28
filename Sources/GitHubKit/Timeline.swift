import Foundation

/// One entry in a pull request's timeline: a comment or a submitted review.
public struct TimelineEntry: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case comment
        case review(Review.State)
    }

    public let id: String
    public let author: User?
    public let date: Date?
    public let kind: Kind
    public let body: String
}

/// A pull request's comments and reviews in the order they happened.
///
/// Pending reviews are left out, and so are reviews that only carry line
/// comments: they have no summary to show, and their comments are in the diff.
public func timeline(of detail: PullRequestDetail) -> [TimelineEntry] {
    let comments = detail.comments.map {
        TimelineEntry(id: $0.id, author: $0.author, date: $0.createdAt, kind: .comment, body: $0.body)
    }
    let reviews = detail.reviews.compactMap { review -> TimelineEntry? in
        if review.state == .pending { return nil }
        if review.state == .commented, review.body.isEmpty { return nil }
        return TimelineEntry(
            id: review.id, author: review.author, date: review.submittedAt, kind: .review(review.state), body: review.body
        )
    }
    return (comments + reviews).sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
}

/// One item of a pull request's activity: a comment, a submitted review, or a review thread.
public enum ActivityItem: Identifiable, Hashable, Sendable {
    case entry(TimelineEntry)
    case thread(ReviewThread)

    public var id: String {
        switch self {
        case .entry(let entry): entry.id
        case .thread(let thread): thread.id
        }
    }

    /// The item's date. A thread has the date of its first comment.
    var date: Date? {
        switch self {
        case .entry(let entry): entry.date
        case .thread(let thread): thread.comments.first?.createdAt
        }
    }
}

/// Returns a pull request's comments, reviews, and review threads, sorted by date.
///
/// A review comment has the date its author wrote it, and a review has the date it was
/// submitted. So a review's threads come before the review's own summary.
public func activity(of detail: PullRequestDetail) -> [ActivityItem] {
    let items = timeline(of: detail).map(ActivityItem.entry) + detail.reviewThreads.map(ActivityItem.thread)
    return items.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
}
