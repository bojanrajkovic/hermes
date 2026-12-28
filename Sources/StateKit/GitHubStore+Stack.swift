import Foundation
import GitHubKit

extension GitHubStore {
    /// Returns the pull requests of `pullRequest`'s stack, bottom first, or an empty array when
    /// `pullRequest` isn't in a stack.
    ///
    /// After `loadStack(of:)` finishes, the result has every member that GitHub lists, including
    /// the merged and closed ones. Before then, it has only the members in the account's open list.
    public func stackMembers(of pullRequest: PullRequest) -> [PullRequest] {
        guard let stackID = pullRequest.stack?.stackID else { return [] }
        return stacks[stackID]?.compactMap { pullRequests[$0] } ?? stack(of: pullRequest)
    }

    /// Returns the pull requests that merge when `pullRequest` merges, bottom first. For a stacked
    /// pull request, they are the open stack members below it and then the pull request itself.
    ///
    /// Call `loadStack(of:)` first to get every member. Until the stack is loaded, the result
    /// includes only the members in the account's open list.
    public func mergeSet(of pullRequest: PullRequest) -> [PullRequest] {
        pullRequest.mergeSet(among: stackMembers(of: pullRequest).filter { $0.state == .open })
    }

    /// Loads the members of `pullRequest`'s stack from GitHub, for the merge confirmations in
    /// both apps and for the iOS app's stack page.
    ///
    /// The account's refresh already reloads the members that are in its open list. `loadStack`
    /// sends one request for each of the remaining members, all at the same time. The remaining
    /// members are:
    ///
    /// - the closed members;
    /// - the merged members that the store doesn't have;
    /// - the open members that aren't in the account's open list.
    public func loadStack(of pullRequest: PullRequest) async {
        guard let entry = pullRequest.stack else { return }
        let repository = pullRequest.repository
        do {
            let members = try await client.stackPullRequests(repository: repository, number: entry.stackNumber)
                .map { ItemKey(repository: repository, number: $0) }
            let listed = Set(lists(of: repository.owner).openPullRequests)
            await withTaskGroup(of: Void.self) { group in
                // A merged pull request stays merged, so the load reuses the store's copy of it.
                for key in members where !listed.contains(key) && pullRequests[key]?.state != .merged {
                    group.addTask { await self.refetch(key) }
                }
            }
            // A cancelled load leaves the table as it was, because its member requests didn't finish.
            if Task.isCancelled { return }

            stacks[entry.stackID] = members
            let missing = members.filter { pullRequests[$0] == nil }.map { "#\($0.number)" }
            stackErrors[entry.stackID] = missing.isEmpty ? nil : "Couldn't load \(missing.formatted(.list(type: .and)))."
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            stackErrors[entry.stackID] = describe(error)
        }
    }
}
