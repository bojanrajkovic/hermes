import Foundation
import GitHubKit
import os

private let log = Logger(subsystem: "com.coderinserepeat.hermes", category: "webhooks")

/// Applies the changes in webhook events to a store. The events come from a webhook forwarder or a relay.
@MainActor
public final class WebhookUpdates {
    private let github: GitHubStore
    private let shows: (String) -> Bool
    private var bursts = EventBursts()

    /// - Parameter shows: Whether a screen shows the lists of the account with this login.
    public init(store: GitHubStore, shows: @escaping (String) -> Bool) {
        github = store
        self.shows = shows
    }

    /// Applies a delivery from a relay to the store.
    public func apply(_ event: RelayEvent) {
        guard let webhook = WebhookEvent(payload: event.payload) else {
            return Relays.log.info("relay event \(event.name, privacy: .public) names no repository")
        }
        Relays.log.info("relay event \(event.name, privacy: .public) for \(webhook.repository.description, privacy: .public)")
        // For a `repository` event, the `apply` call below refreshes the whole account. Marking the repositories stale makes that refresh load them too.
        if reloadsRepositories(event: event.name) { github.markRepositoriesStale(webhook.repository.owner) }
        apply(webhook, part: EventPart(event: event.name))
    }

    /// Takes in what a webhook says changed and puts it in the store. For a pull request
    /// Hermes holds, the change goes into its record, detail, or checks. What the payload
    /// can't carry loads instead, but only while a screen shows it. A pull request Hermes doesn't
    /// hold loads the account, which is how a new pull request joins the lists.
    public func apply(_ event: WebhookEvent) { apply(event, part: nil) }

    /// - Parameter part: Which part of the pull request changed, when the event's name says
    ///   and the payload can't be read.
    private func apply(_ event: WebhookEvent, part: EventPart?) {
        // A relay sends events for every repository the user can see. One in an account no
        // screen shows has nothing to update.
        guard shows(event.repository.owner) else { return }
        let login = event.repository.owner
        if let number = event.issue { return reloadIssue(ItemKey(repository: event.repository, number: number)) }
        let held = event.pullRequest(among: github.heldPullRequests)
        log.debug("event for \(event.repository.description, privacy: .public) #\(held?.number ?? 0)")

        guard let held else {
            // The account's own load finds a new pull request, and one whose new head Hermes has
            // not heard of yet. A busy repository sends many such events, so they share loads.
            return load(.account(login)) { [github] in await github.refresh(login) }
        }
        let key = held.key
        let head = CommitKey(repository: held.repository, oid: held.headOID)
        switch event.change {
        case .pullRequest(let fields, let reloads)?:
            // Deliveries can arrive out of order. A payload older than the record's last changes nothing.
            if github.apply(fields, to: key) { applyToDetail(event.change, of: key) }
            if reloads { load(.record(key)) { [github] in await github.refetch(key) } }
        case .comment?:
            // A comment changes nothing a row shows.
            applyToDetail(event.change, of: key)
        case .review?:
            applyToDetail(event.change, of: key)
            // The row's review decision is GitHub's to work out.
            load(.record(key)) { [github] in await github.refetch(key) }
        case .reply?, .threadResolved?, .threads?:
            // A row shows none of it.
            if let change = event.change, !github.applyToThreads(change, for: key) { loadDetailIfShown(key) }
        case .status?, .checkRun?, .checks?:
            // The checks shown are the head commit's. A check on an older commit isn't among them.
            if let change = event.change, event.commit == held.headOID, !github.applyToChecks(change, for: head) {
                loadChecksIfShown(head)
            }
            // The row's rollup is GitHub's to work out.
            load(.record(key)) { [github] in await github.refetch(key) }
        case nil:
            // A forwarder's delivery has no name. One that names a commit is a status or a check.
            switch part ?? (event.commit == nil ? nil : .checks) {
            case .threads?: loadDetailIfShown(key)
            case .checks?: loadChecksIfShown(head)
            case nil: loadDetailIfShown(key)
            }
            load(.record(key)) { [github] in await github.refetch(key) }
        }
    }

    /// Puts a change into the pull request's detail, or loads the detail when the change can't go in.
    private func applyToDetail(_ change: WebhookChange?, of key: ItemKey) {
        if let change, github.applyToDetail(change, for: key) { return }
        loadDetailIfShown(key)
    }

    /// Loads a pull request's detail while a screen shows the pull request. A closed one
    /// loads its detail when it opens again, so a change it missed shows then.
    private func loadDetailIfShown(_ key: ItemKey) {
        guard github.isShowing(.pullRequest(key)) else { return }
        load(.detail(key)) { [github] in await github.loadDetail(key) }
    }

    /// Loads a commit's checks while a screen shows them. A screen that opens later loads them itself.
    private func loadChecksIfShown(_ commit: CommitKey) {
        guard github.isShowing(.checks(commit)) else { return }
        load(.checks(commit)) { [github] in await github.loadChecks(commit) }
    }

    /// An issue was opened, closed, edited, or commented on. Its record and its repository's
    /// loaded list load again, when the store holds them. The list's page carries the
    /// repository's open issue count.
    private func reloadIssue(_ key: ItemKey) {
        if github.issue(key) != nil { load(.record(key)) { [github] in await github.refetch(key) } }
        if github.issueLists[key.repository] != nil {
            load(.issues(key.repository)) { [github] in await github.reloadIssues(of: key.repository) }
        }
    }

    /// Runs `operation` for the first event of a burst that loads `target`, and once more, a
    /// few seconds later, for the events that came while it ran.
    private func load(_ target: EventLoad, _ operation: @escaping () async -> Void) {
        guard bursts.shouldLoad(target) else { return }
        Task {
            repeat {
                await operation()
                try? await Task.sleep(for: Self.eventSpacing)
            } while bursts.loaded(target)
        }
    }

    /// How long after loading a pull request for an event Hermes waits before loading it
    /// again for the events that came meanwhile.
    private static let eventSpacing: Duration = .seconds(5)
}
