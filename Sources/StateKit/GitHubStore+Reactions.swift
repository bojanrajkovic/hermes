import Foundation
import GitHubKit

/// The changes to one subject's reactions that GitHub hasn't answered yet.
struct ReactionChanges {
    /// The reactions that GitHub last confirmed for the subject, without the changes that are
    /// still waiting.
    var confirmed: [ReactionGroup]
    var waiting = 0
    var last: Task<Void, any Error>?
}

extension GitHubStore {
    /// Returns the reactions to a loaded description, comment, or review.
    ///
    /// - Parameters:
    ///   - subjectID: The node ID of the pull request, issue, comment, or review. Pass the
    ///     ID of a pull request or an issue to get the reactions to its description.
    ///   - key: The pull request or issue that the subject belongs to.
    /// - Returns: Nil when the subject isn't loaded.
    public func reactions(of subjectID: String, in key: ItemKey) -> [ReactionGroup]? {
        if let detail = details[key] { return detail.reactions(of: subjectID).map { detail[keyPath: $0] } }
        if let detail = issueDetails[key] { return issueReactions(of: subjectID, in: key).map { detail[keyPath: $0] } }
        return nil
    }

    /// Adds the viewer's reaction of this kind, or removes it if the viewer already has it. The
    /// store shows the change at once, then replaces it with GitHub's answer.
    ///
    /// The store sends a subject's changes to GitHub one at a time, in the order that the viewer
    /// made them. It shows only the last answer, so an earlier answer can't undo a later tap.
    ///
    /// - Parameters:
    ///   - subjectID: The node ID of the pull request, issue, comment, or review.
    ///   - key: The pull request or issue that the subject belongs to.
    /// - Throws: The error from the request. If no later change is waiting, the store then shows
    ///   the reactions that GitHub last confirmed.
    public func toggleReaction(_ kind: ReactionKind, on subjectID: String, in key: ItemKey) async throws {
        guard let shown = reactions(of: subjectID, in: key) else { return }
        let hasReacted = shown.contains { $0.kind == kind && $0.viewerHasReacted }
        var changes = reactionChanges[subjectID] ?? ReactionChanges(confirmed: shown)
        let previous = changes.last

        let change = Task {
            _ = await previous?.result
            defer { finishReactionChange(on: subjectID, in: key) }
            // Assigning the awaited value straight to `reactionChanges[subjectID]?.confirmed` would
            // hold write access to the dictionary entry across the `await`. A second tap would write
            // to that entry during the access, and the app would crash.
            let answer = hasReacted
                ? try await client.removeReaction(kind, from: subjectID)
                : try await client.addReaction(kind, to: subjectID)
            reactionChanges[subjectID]?.confirmed = answer
        }
        changes.waiting += 1
        changes.last = change
        reactionChanges[subjectID] = changes
        setReactions(shown.toggling(kind), of: subjectID, in: key)

        try await change.value
    }

    /// Shows the reactions that GitHub last confirmed if no other change to the subject is waiting.
    private func finishReactionChange(on subjectID: String, in key: ItemKey) {
        reactionChanges[subjectID]?.waiting -= 1
        guard let changes = reactionChanges[subjectID], changes.waiting == 0 else { return }
        reactionChanges[subjectID] = nil
        setReactions(changes.confirmed, of: subjectID, in: key)
    }

    /// Replaces a subject's reactions. A detail load that was running during the change runs
    /// again, because its answer may be older than the change.
    private func setReactions(_ reactions: [ReactionGroup], of subjectID: String, in key: ItemKey) {
        if let path = details[key]?.reactions(of: subjectID) {
            details[key]?[keyPath: path] = reactions
        } else if let path = issueReactions(of: subjectID, in: key) {
            issueDetails[key]?[keyPath: path] = reactions
        }
        detailWrites[key, default: 0] += 1
    }

    /// Finds a subject's reactions in an issue's detail. `IssueDetail` has no ID, so this compares
    /// `subjectID` with the ID in the issue's record.
    private func issueReactions(of subjectID: String, in key: ItemKey) -> WritableKeyPath<IssueDetail, [ReactionGroup]>? {
        if issues[key]?.id == subjectID { return \.reactions }
        guard let index = issueDetails[key]?.comments.firstIndex(where: { $0.id == subjectID }) else { return nil }
        return \.comments[index].reactions
    }
}

extension PullRequestDetail {
    /// Finds the reactions of the description, comment, review, or thread comment with this node ID.
    fileprivate func reactions(of subjectID: String) -> WritableKeyPath<PullRequestDetail, [ReactionGroup]>? {
        if id == subjectID { return \.reactions }
        if let index = comments.firstIndex(where: { $0.id == subjectID }) { return \.comments[index].reactions }
        if let index = reviews.firstIndex(where: { $0.id == subjectID }) { return \.reviews[index].reactions }
        for (thread, value) in reviewThreads.enumerated() {
            if let index = value.comments.firstIndex(where: { $0.id == subjectID }) {
                return \.reviewThreads[thread].comments[index].reactions
            }
        }
        return nil
    }
}
