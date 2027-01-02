import Foundation

/// Someone who acts on GitHub: a person, a bot, or an organization.
public struct User: Sendable, Hashable, Codable {
    public let login: String
    public let avatarURL: URL
    /// True for GitHub Apps such as Renovate or Dependabot.
    public let isBot: Bool

    public init(login: String, avatarURL: URL, isBot: Bool) {
        self.login = login
        self.avatarURL = avatarURL
        self.isBot = isBot
    }

    private enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case login
        case avatarURL = "avatarUrl"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        login = try container.decode(String.self, forKey: .login)
        avatarURL = try container.decode(URL.self, forKey: .avatarURL)
        isBot = try container.decode(String.self, forKey: .typename) == "Bot"
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isBot ? "Bot" : "User", forKey: .typename)
        try container.encode(login, forKey: .login)
        try container.encode(avatarURL, forKey: .avatarURL)
    }
}

/// An owner of repositories: the viewer's personal account or an organization
/// the viewer belongs to.
public struct Account: Sendable, Hashable, Identifiable {
    public enum Kind: Sendable, Hashable {
        case personal
        case organization
    }

    public let kind: Kind
    public let login: String
    /// The display name. Nil when the account has not set one.
    public let name: String?
    public let avatarURL: URL
    /// Whether the viewer is an owner of the organization. False for the personal account.
    public let canAdminister: Bool

    public var id: String { login }

    public init(kind: Kind, login: String, name: String?, avatarURL: URL, canAdminister: Bool = false) {
        self.kind = kind
        self.login = login
        self.name = name
        self.avatarURL = avatarURL
        self.canAdminister = canAdminister
    }
}

/// The signed-in user's profile and organizations.
public struct ViewerProfile: Sendable, Hashable {
    public let login: String
    public let name: String?
    public let avatarURL: URL
    public let bio: String?
    public let company: String?
    public let location: String?
    /// The public email address. Nil when the user shows none on their profile.
    public let email: String?
    public let profileURL: URL
    /// The organizations the viewer belongs to, in GitHub's order.
    public let organizations: [Account]

    /// The personal account first, then the organizations sorted by login.
    public var accounts: [Account] {
        let personal = Account(kind: .personal, login: login, name: name, avatarURL: avatarURL)
        return [personal] + organizations.sorted { $0.login.localizedStandardCompare($1.login) == .orderedAscending }
    }

    /// Returns the viewer's account with this login, ignoring case. Callers use it to check a
    /// saved login, because the viewer can leave an organization between launches.
    ///
    /// - Returns: Nil when `login` is nil or the viewer has no such account.
    public func account(_ login: String?) -> Account? {
        accounts.first { $0.login.caseInsensitiveCompare(login ?? "") == .orderedSame }
    }

    public init(
        login: String, name: String?, avatarURL: URL, bio: String?, company: String?, location: String?,
        email: String?, profileURL: URL, organizations: [Account]
    ) {
        self.login = login
        self.name = name
        self.avatarURL = avatarURL
        self.bio = bio
        self.company = company
        self.location = location
        self.email = email
        self.profileURL = profileURL
        self.organizations = organizations
    }
}

/// A repository's owner and name. Two references are equal when their owners and names match
/// without regard to case, because GitHub treats such names as the same repository.
public struct RepositoryRef: Sendable, Hashable, CustomStringConvertible {
    public let owner: String
    public let name: String

    /// `owner/name`.
    public var description: String { "\(owner)/\(name)" }

    public init(owner: String, name: String) {
        self.owner = owner
        self.name = name
    }

    public static func == (lhs: RepositoryRef, rhs: RepositoryRef) -> Bool {
        lhs.owner.lowercased() == rhs.owner.lowercased() && lhs.name.lowercased() == rhs.name.lowercased()
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(owner.lowercased())
        hasher.combine(name.lowercased())
    }
}

extension RepositoryRef: Codable {
    private enum CodingKeys: String, CodingKey { case owner, name }
    private struct Owner: Codable { let login: String }

    /// Decodes GraphQL's `{ name owner { login } }`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        owner = try container.decode(Owner.self, forKey: .owner).login
        name = try container.decode(String.self, forKey: .name)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Owner(login: owner), forKey: .owner)
        try container.encode(name, forKey: .name)
    }
}

/// A label on an issue or pull request.
public struct GitHubLabel: Sendable, Hashable, Codable {
    public let name: String
    /// Six hex digits without a leading `#`.
    public let color: String

    public init(name: String, color: String) {
        self.name = name
        self.color = color
    }
}

/// A repository with its open issue count.
public struct Repository: Sendable, Hashable, Identifiable {
    public let ref: RepositoryRef
    public let url: URL
    public let isPrivate: Bool
    public var openIssueCount: Int
    /// The size of the repository's Git data on GitHub's disk, in kilobytes, including its history.
    /// Nil when GitHub doesn't report a size, for example when the repository is empty.
    public let diskUsage: Int?

    public var id: RepositoryRef { ref }

    public init(ref: RepositoryRef, url: URL, isPrivate: Bool, openIssueCount: Int, diskUsage: Int?) {
        self.ref = ref
        self.url = url
        self.isPrivate = isPrivate
        self.openIssueCount = openIssueCount
        self.diskUsage = diskUsage
    }
}

extension Repository: Codable {
    private enum CodingKeys: String, CodingKey { case url, isPrivate, issues, diskUsage }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ref = try RepositoryRef(from: decoder)
        url = try container.decode(URL.self, forKey: .url)
        isPrivate = try container.decode(Bool.self, forKey: .isPrivate)
        openIssueCount = try container.decode(TotalCount.self, forKey: .issues).totalCount
        diskUsage = try container.decodeIfPresent(Int.self, forKey: .diskUsage)
    }

    public func encode(to encoder: any Encoder) throws {
        try ref.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(url, forKey: .url)
        try container.encode(isPrivate, forKey: .isPrivate)
        try container.encode(TotalCount(totalCount: openIssueCount), forKey: .issues)
        try container.encodeIfPresent(diskUsage, forKey: .diskUsage)
    }
}

/// The viewer's permission on a repository, from GitHub's `viewerPermission`.
public enum RepositoryPermission: String, Decodable, Sendable {
    case admin = "ADMIN", maintain = "MAINTAIN", write = "WRITE", triage = "TRIAGE", read = "READ"

    /// Write or better: the repositories Hermes loads in full.
    public var canPush: Bool {
        switch self {
        case .admin, .maintain, .write: true
        case .triage, .read: false
        }
    }
}
