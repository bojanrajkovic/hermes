import CryptoKit
import Foundation

/// An event that the relay notifies the user about as soon as it happens. The raw values are the
/// relay's codes. `plans/relay.md` lists who gets each one.
public enum AlertReason: String, CaseIterable, Sendable {
    case reviewRequested = "review_requested"
    case teamReviewRequested = "team_review_requested"
    /// Somebody submitted a review of the user's pull request.
    case review
    /// Somebody commented on the user's pull request.
    case comment
    case mention
    case checksFailed = "checks_failed"
}

/// A pull request state that Hermes looks for after a silent push. The raw values are the relay's codes.
public enum StateReason: String, CaseIterable, Codable, Sendable {
    case readyToMerge = "ready_to_merge"
    /// Somebody pushed commits after the user's review.
    case newCommits = "new_commits"
    /// The pull request conflicts with its base branch, or its base branch was merged.
    case conflicts
}

/// Anything that the user can choose to be notified about.
public enum PushReason: Hashable, CaseIterable, Sendable {
    case alert(AlertReason)
    case state(StateReason)

    public static let allCases = AlertReason.allCases.map(Self.alert) + StateReason.allCases.map(Self.state)

    /// The relay's code for the reason.
    public var code: String {
        switch self {
        case .alert(let reason): reason.rawValue
        case .state(let reason): reason.rawValue
        }
    }
}

/// The `push` part of the hello that an iPhone or iPad sends to a relay.
public struct RelayPush: Encodable, Equatable, Sendable {
    /// Which of Apple's servers issued the device token.
    public enum Environment: String, Encodable, Sendable {
        case production, sandbox
    }

    /// Apple's token for the app on this device, in hex.
    let token: String
    let environment: Environment
    /// The hashes of the user's teams.
    let teams: [String]
    /// The codes of the reasons to notify about. An empty list turns notifications off.
    let reasons: [String]
    /// The hashes of the repositories that the user ignores. The relay skips alerts about them.
    let ignored: [String]

    public init(
        deviceToken: String, environment: Environment, teams: Set<Reviewer>, reasons: Set<PushReason>, ignored: Set<RepositoryRef>
    ) {
        token = deviceToken
        self.environment = environment
        // Sorts the lists, so that two registrations with the same contents are equal.
        self.teams = teams.compactMap {
            if case .team(let organization, let slug) = $0 { RelayName.team(organization: organization, slug: slug).hash } else { nil }
        }.sorted()
        self.reasons = reasons.map(\.code).sorted()
        self.ignored = ignored.map { RelayName.repository($0).hash }.sorted()
    }

    /// The same device's registration with every notification off. A relay that receives it deletes what it
    /// stores about the device.
    public var turnedOff: RelayPush { RelayPush(deviceToken: token, environment: environment, teams: [], reasons: [], ignored: []) }
}

/// A user, team, or repository that the relay identifies only by a hash. `nameHash` in `relay/src/notify.ts` computes
/// the same hashes.
public enum RelayName: Sendable {
    /// A user, by GitHub's numeric ID.
    case user(Int)
    case login(String)
    case team(organization: String, slug: String)
    case repository(RepositoryRef)

    /// The SHA-256, in hex, of the lowercased name after its kind, such as `team:acme/reviewers`.
    public var hash: String {
        let text = switch self {
        case .user(let id): "user:\(id)"
        case .login(let login): "login:\(login)"
        case .team(let organization, let slug): "team:\(organization)/\(slug)"
        case .repository(let repository): "repository:\(repository)"
        }
        return sha256(text.lowercased())
    }
}

/// Returns the SHA-256 of `text`, in hex.
func sha256(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// The contents of a relay's alert, which is about one event.
public struct PushAlert: Equatable, Sendable {
    /// The comment or review that a push is about, by its ID. GitHub serves each kind at a different address.
    public enum Remark: Equatable, Sendable {
        /// A comment in the conversation of a pull request or an issue.
        case comment(Int)
        /// A comment on the diff.
        case reviewComment(Int)
        case review(Int)
    }

    /// GitHub's numeric ID of the repository.
    public let repository: Int
    /// The number of the pull request or the issue.
    public let number: Int
    public let reason: AlertReason
    /// Nil for an alert without a comment or a review, such as a review request.
    public let remark: Remark?

    /// Reads the `hermes` object of a push. Nil for a push that isn't a relay's alert.
    ///
    /// - Parameter userInfo: The push's whole payload.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let fields = userInfo["hermes"] as? [String: Any] else { return nil }
        self.init(fields: fields)
    }

    /// Reads the fields that a push and an event message have in common. Nil when a field is missing or the
    /// reason is unknown.
    init?(fields: [String: Any]) {
        guard let repository = fields["repository"] as? Int, let number = fields["number"] as? Int,
              let reason = (fields["reason"] as? String).flatMap(AlertReason.init)
        else { return nil }
        self.repository = repository
        self.number = number
        self.reason = reason
        remark = (fields["comment"] as? Int).map(Remark.comment)
            ?? (fields["reviewComment"] as? Int).map(Remark.reviewComment)
            ?? (fields["review"] as? Int).map(Remark.review)
    }

    /// Reads the hash of the notified user's ID from a push. Every push from a relay has one, including a silent push.
    public static func user(in userInfo: [AnyHashable: Any]) -> String? {
        (userInfo["hermes"] as? [String: Any])?["user"] as? String
    }
}

/// The `notify` object of an event message, which says why the event should notify the user of a Mac.
public struct RelayNotification: Equatable, Sendable {
    public let alert: PushAlert
    /// The team that was asked for a review, such as `acme/reviewers`. Nil for every reason except
    /// `teamReviewRequested`.
    public let team: String?

    /// Reads a `notify` object. Nil when a field is missing, when the reason is unknown, or when a team
    /// review request has no `team` field.
    init?(fields: [String: Any]) {
        guard let alert = PushAlert(fields: fields) else { return nil }
        let team = alert.reason == .teamReviewRequested ? fields["team"] as? String : nil
        guard alert.reason != .teamReviewRequested || team != nil else { return nil }
        self.alert = alert
        self.team = team
    }

    /// Returns whether to notify the user. The relay doesn't know the user's teams, so this checks that the user is on
    /// the team that was asked for a review.
    ///
    /// - Parameters:
    ///   - reasons: The reasons whose switches are on.
    ///   - teams: The user's teams.
    public func isWanted(reasons: Set<AlertReason>, teams: Set<Reviewer>) -> Bool {
        guard reasons.contains(alert.reason) else { return false }
        guard let team else { return true }
        return teams.contains {
            // GitHub logins and team slugs are case-insensitive.
            if case .team(let organization, let slug) = $0 { "\(organization)/\(slug)".lowercased() == team.lowercased() } else { false }
        }
    }
}

extension Sequence where Element == SignIn {
    /// Returns the sign-in of the user that a push is for.
    ///
    /// - Parameter hash: The hash of the user's ID, from the push.
    public func user(withHash hash: String) -> SignIn? {
        first { $0.userID.map { RelayName.user($0).hash } == hash }
    }
}
