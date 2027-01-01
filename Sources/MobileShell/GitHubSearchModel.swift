#if os(iOS)
import Foundation
import GitHubKit

/// Runs the Search tab's GitHub searches, and stores the results, the loading state, and the last error.
@Observable @MainActor
final class GitHubSearchModel {
    /// Everything that the search has loaded so far. Nil until the first page loads.
    private(set) var results: GitHubSearchResults?
    /// Whether a page is loading, or a search is waiting for the user to stop typing.
    private(set) var isLoading = false
    /// Why the last page didn't load.
    private(set) var error: String?

    private let client: GitHubClient
    @ObservationIgnored private var query: String?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(client: GitHubClient) {
        self.client = client
    }

    /// Cancels the pending or running search and clears the results. Then it searches for `query` after `delay`.
    /// - Parameter query: The text to send to GitHub. Pass nil to clear the results without starting a search.
    func search(for query: String?, after delay: Duration = .zero) {
        self.query = query
        results = nil
        load(after: delay)
    }

    /// Loads the next page of pull requests and issues.
    func showMore() { load(after: .zero) }

    private func load(after delay: Duration) {
        task?.cancel()
        error = nil
        isLoading = query != nil
        guard let query else { return }
        task = Task {
            do {
                try await Task.sleep(for: delay)
                let loaded = try await nextPage(of: query)
                try Task.checkCancellation()
                results = loaded
            } catch {
                // A newer call to `load` cancelled this task and has already set `error` and `isLoading`.
                if Task.isCancelled { return }
                self.error = Self.message(for: error)
            }
            isLoading = false
        }
    }

    /// Returns `results` with the next page added, or the first page when nothing has loaded.
    private func nextPage(of query: String) async throws -> GitHubSearchResults {
        #if DEBUG
        if Demo.isOn { return Demo.searchResults(after: results) }
        #endif
        guard var results, let cursor = results.items.nextCursor else { return try await client.search(query) }
        let page = try await client.searchItems(query, after: cursor)
        results.items = ItemHits(hits: results.items.hits + page.hits, totalCount: page.totalCount, nextCursor: page.nextCursor)
        return results
    }

    private static func message(for error: any Error) -> String {
        if case GitHubError.rateLimited = error { return "GitHub limits how often you can search. Try again in a minute." }
        return describe(error)
    }
}
#endif
