import Foundation
import GitHubKit

extension GitHubStore {
    /// Loads an issue's description and comments unless the last load saw the issue's
    /// current record. The issue view calls it when it opens and when the record's update
    /// time moves, which the account's refresh and webhooks make happen.
    public func loadIssueDetailIfStale(_ key: ItemKey) async {
        if let loadedFor = issueDetailLoadedFor[key], loadedFor == issues[key]?.updatedAt { return }
        await loadIssueDetail(key)
    }

    /// Loads an issue's description and first 100 comments. The comment count goes into the
    /// issue's record, which every view reads it from.
    ///
    /// If the viewer changes a reaction while the request runs, GitHub's answer may be older than
    /// the change, so this loads the detail again.
    public func loadIssueDetail(_ key: ItemKey) async {
        let updatedAt = issues[key]?.updatedAt
        do {
            var before: Int
            var loaded: (detail: IssueDetail, commentCount: Int)
            repeat {
                before = detailWrites[key, default: 0]
                loaded = try await client.issueDetail(repository: key.repository, number: key.number)
            } while detailWrites[key, default: 0] != before
            issueDetails[key] = loaded.detail
            issues[key]?.commentCount = loaded.commentCount
            issueDetailErrors[key] = nil
            issueDetailLoadedFor[key] = updatedAt
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            // Unrecorded, so opening the issue again tries again.
            issueDetailErrors[key] = describe(error)
        }
    }
}
