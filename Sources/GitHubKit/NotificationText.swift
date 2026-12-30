import Foundation
import UserNotifications

/// The text of a notification about a pull request or an issue, and the page that a tap on it opens.
public struct NotificationText: Equatable, Sendable {
    /// The title of the pull request or issue.
    public let title: String
    public let key: ItemKey
    /// What happened, in one sentence.
    public let body: String
    /// The page on github.com, with the anchor of the comment or review.
    public let url: URL

    public init(title: String, key: ItemKey, body: String, url: URL) {
        self.title = title
        self.key = key
        self.body = body
        self.url = url
    }
}

extension UNMutableNotificationContent {
    /// Replaces the notification's text, and stores the page that a tap opens. Notifications about
    /// the same pull request share a thread, so iOS groups them.
    public func show(_ text: NotificationText) {
        title = text.title
        subtitle = "\(text.key.repository) #\(text.key.number)"
        body = text.body
        threadIdentifier = "\(text.key)"
        userInfo[Self.urlKey] = text.url.absoluteString
    }

    fileprivate static let urlKey = "url"
}

extension UNUserNotificationCenter {
    /// Posts a notification from this device.
    ///
    /// - Parameters:
    ///   - id: A notification with the same ID replaces the earlier one.
    ///   - sound: Nil for a silent notification.
    public func post(_ text: NotificationText, id: String, sound: UNNotificationSound? = nil) async throws {
        let content = UNMutableNotificationContent()
        content.show(text)
        content.sound = sound
        try await add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}

extension UNNotificationContent {
    /// The page that a tap on the notification opens. Nil for a notification that still has the relay's
    /// own text, because the push contains no address.
    public var page: URL? {
        (userInfo[UNMutableNotificationContent.urlKey] as? String).flatMap { URL(string: $0) }
    }

    /// The pull request or issue that the notification is about. Nil when `page` is nil.
    public var item: ItemKey? {
        switch page.flatMap(DeepLink.init(url:)) {
        case .pullRequest(let repository, let number, _), .issue(let repository, let number, _):
            ItemKey(repository: repository, number: number)
        case .repository, .stack, nil: nil
        }
    }
}

// MARK: Loading

/// A pull request or an issue, from `GET /repositories/{id}/issues/{number}`. GitHub serves both at this path.
struct RESTItem: Decodable, Equatable, Sendable {
    let title: String
    let body: String?
    let html_url: URL
    /// Nil when the author's account was deleted.
    let user: RESTActor?
}

struct RESTActor: Decodable, Equatable, Sendable {
    let login: String
}

/// A comment or a review.
struct RESTRemark: Decodable, Equatable, Sendable {
    let body: String?
    let html_url: URL
    let user: RESTActor?
    /// The review's verdict, such as `APPROVED`. Nil for a comment.
    let state: String?
}

extension NotificationText {
    /// Loads the text of a push's alert with the notified user's token.
    ///
    /// - Parameter user: The hash of the user's ID, from the push.
    /// - Throws: `GitHubError.signedOut` when the user isn't signed in on this device, and the errors
    ///   of `SignInStorage.all()` and `load(for:client:)`.
    public static func load(
        for alert: PushAlert, user: String, storage: any SignInStorage = KeychainStorage(), session: URLSession = .shared
    ) async throws -> NotificationText {
        guard let signIn = try storage.all().user(withHash: user) else { throw GitHubError.signedOut }
        let tokens = TokenStore(storage: storage, session: session)
        return try await load(for: alert, client: GitHubClient(session: session, login: signIn.login, tokens: tokens))
    }

    /// Loads the alert's pull request or issue from GitHub, and writes the notification.
    ///
    /// - Throws: The errors of `GitHubClient.get(_:as:)`, and `GitHubError.decoding` when the answer isn't about a
    ///   pull request or an issue.
    public static func load(for alert: PushAlert, client: GitHubClient) async throws -> NotificationText {
        async let item = client.get("/repositories/\(alert.repository)/issues/\(alert.number)", as: RESTItem.self)
        let remark = if let path = alert.remarkPath { try await client.get(path, as: RESTRemark.self) } else { nil as RESTRemark? }
        return try await NotificationText(reason: alert.reason, item: item, remark: remark)
    }

    /// Writes the notification for an event.
    ///
    /// - Parameter remark: The event's comment or review. Nil for other events, such as a review request.
    /// - Throws: `GitHubError.decoding` when `item.html_url` isn't the address of a pull request or an issue.
    init(reason: AlertReason, item: RESTItem, remark: RESTRemark?) throws {
        let url = remark?.html_url ?? item.html_url
        let key: ItemKey
        switch DeepLink(url: item.html_url) {
        case .pullRequest(let repository, let number, _), .issue(let repository, let number, _):
            key = ItemKey(repository: repository, number: number)
        case .repository, .stack, nil:
            throw GitHubError.decoding(description: "not a pull request or an issue: \(item.html_url)")
        }
        self.init(title: item.title, key: key, body: Self.sentence(for: reason, item: item, remark: remark), url: url)
    }

    private static func sentence(for reason: AlertReason, item: RESTItem, remark: RESTRemark?) -> String {
        // A mention without a comment or a review is in the pull request's description.
        let author = (remark.map(\.user) ?? item.user)?.login ?? "Someone"
        let text = excerpt(of: (remark.map(\.body) ?? item.body) ?? "")

        switch (reason, remark?.state) {
        case (.reviewRequested, _): return "Your review was requested."
        case (.teamReviewRequested, _): return "A team you're on was asked to review."
        case (.checksFailed, _): return "Checks failed."
        case (.mention, _): return text.isEmpty ? "\(author) mentioned you." : "\(author) mentioned you: \(text)"
        case (.review, "APPROVED"): return "\(author) approved."
        case (.review, "CHANGES_REQUESTED"): return "\(author) requested changes."
        case (.review, _), (.comment, _): return text.isEmpty ? "\(author) commented." : "\(author): \(text)"
        }
    }

    /// The maximum length of an excerpt, in characters. The Lock Screen shows about this much.
    private static let excerptLength = 150

    /// Returns the start of a comment as plain text on one line. It leaves out code blocks, quotes, HTML
    /// tags, and Markdown's punctuation, and shows an image as its alternative text.
    static func excerpt(of markdown: String) -> String {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return "" }

        var text = ""
        var lastBlock: PresentationIntent?
        for run in parsed.runs {
            let isLeftOut = run.presentationIntent?.components.contains {
                switch $0.kind {
                case .codeBlock, .blockQuote: true
                default: false
                }
            } ?? false
            let isHTML = !(run.inlinePresentationIntent ?? []).isDisjoint(with: [.inlineHTML, .blockHTML])
            guard !isLeftOut, !isHTML else { continue }
            if run.presentationIntent != lastBlock { text += " " }
            lastBlock = run.presentationIntent
            text += String(parsed[run.range].characters)
        }

        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard words.count > excerptLength else { return words }
        // Cuts at a space. A text with no space in it, such as a long address, is cut at the limit.
        let start = words.prefix(excerptLength)
        return "\(start.lastIndex(of: " ").map { start[..<$0] } ?? start)…"
    }
}

extension PushAlert {
    /// The path of the comment or review in GitHub's REST API.
    var remarkPath: String? {
        switch remark {
        case .comment(let id): "/repositories/\(repository)/issues/comments/\(id)"
        case .reviewComment(let id): "/repositories/\(repository)/pulls/comments/\(id)"
        case .review(let id): "/repositories/\(repository)/pulls/\(number)/reviews/\(id)"
        case nil: nil
        }
    }
}
