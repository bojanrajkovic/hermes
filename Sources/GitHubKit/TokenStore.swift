import Foundation
import Security

/// A GitHub user signed in on this device through device sign-in, with their tokens.
public struct SignIn: Sendable, Equatable, Codable, Identifiable {
    public let login: String
    /// The display name. Nil when the user has not set one.
    public let name: String?
    public let avatarURL: URL
    public var token: UserToken

    public var id: String { login }

    public init(login: String, name: String?, avatarURL: URL, token: UserToken) {
        self.login = login
        self.name = name
        self.avatarURL = avatarURL
        self.token = token
    }
}

/// Where `TokenStore` stores the sign-ins between launches.
public protocol SignInStorage: Sendable {
    func all() throws -> [SignIn]
    /// Stores a sign-in in place of the one with the same login, if there is one.
    func save(_ signIn: SignIn) throws
    func remove(login: String) throws
}

/// A Keychain read or write failed.
public struct KeychainError: Error, Sendable, Equatable, LocalizedError {
    public let status: OSStatus

    public var errorDescription: String? {
        "The Keychain returned an error: \(SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)")."
    }
}

/// Stores each sign-in as one Keychain item, with the user's login as the item's
/// account. The items stay on this device, because a refresh token works once and two
/// devices can't share it.
public struct KeychainStorage: SignInStorage {
    public init() {}

    /// A query for every sign-in's item.
    private static var items: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.coderinserepeat.hermes.github"]
    }

    private static func item(_ login: String) -> [CFString: Any] {
        items.merging([kSecAttrAccount: login]) { _, new in new }
    }

    /// Returns every stored sign-in. It skips an item that this build can't decode, so
    /// that item's user has to sign in again.
    public func all() throws -> [SignIn] {
        var found: CFTypeRef?
        let query = Self.items.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitAll]) { _, new in new }
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        guard status != errSecItemNotFound else { return [] }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return (found as? [Data] ?? []).compactMap { try? JSONDecoder().decode(SignIn.self, from: $0) }
    }

    public func save(_ signIn: SignIn) throws {
        let data = try JSONEncoder().encode(signIn)
        var status = SecItemUpdate(Self.item(signIn.login) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            // The item is readable while the device is locked, after the first unlock since the device started.
            let item = Self.item(signIn.login).merging([
                kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func remove(login: String) throws {
        let status = SecItemDelete(Self.item(login) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// Stores the sign-ins and returns their access tokens. When a token is about to
/// expire, the store refreshes it first.
///
/// GitHub accepts a refresh token once, and the answer replaces both tokens. So the
/// store runs one refresh per user at a time, and saves the new pair before it
/// returns the new access token.
public actor TokenStore {
    private let storage: any SignInStorage
    private let session: URLSession
    private let now: @Sendable () -> Date
    private var refreshes: [String: Task<String, any Error>] = [:]
    private let signedOut: AsyncStream<String>.Continuation

    /// Yields the login of each user that the store signs out because their refresh
    /// token no longer works. The stream omits users who sign out through `signOut(_:)`.
    public nonisolated let signOuts: AsyncStream<String>

    /// - Parameters:
    ///   - session: Sends the refresh requests.
    ///   - now: The current time. Tests replace it.
    public init(
        storage: any SignInStorage = KeychainStorage(), session: URLSession = .shared,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.storage = storage
        self.session = session
        self.now = now
        (signOuts, signedOut) = AsyncStream.makeStream()
    }

    /// Stores a new sign-in. It replaces an earlier sign-in of the same user.
    public func add(_ signIn: SignIn) throws {
        try storage.save(signIn)
    }

    /// Removes a user's tokens from this device.
    public func signOut(_ login: String) throws {
        try storage.remove(login: login)
    }

    /// Returns an access token for a signed-in user. The token works for at least the next
    /// few minutes.
    ///
    /// - Throws: `GitHubError.signedOut` when the user isn't signed in, or when their
    ///   refresh token no longer works. In the second case the store removes the
    ///   sign-in and reports the login on `signOuts`. When a refresh fails for any other
    ///   reason, the function throws that error and the store keeps the sign-in.
    public func accessToken(for login: String) async throws -> String {
        if let refresh = refreshes[login] { return try await refresh.value }
        guard let signIn = try storage.all().first(where: { $0.login == login }) else { throw GitHubError.signedOut }

        switch signIn.token.freshness(now: now()) {
        case .usable:
            return signIn.token.accessToken
        case .expired:
            try end(signIn, because: "the refresh token expired")
            throw GitHubError.signedOut
        case .needsRefresh:
            return try await startRefresh(signIn).value
        }
    }

    /// Refreshes a user's tokens after GitHub rejects `accessToken` with HTTP 401. GitHub
    /// rejects a token when the user revokes Hermes on GitHub. It then rejects the refresh
    /// too, and the store signs the user out. The function returns without a refresh when
    /// the stored access token is no longer `accessToken`.
    public func replace(rejected accessToken: String, for login: String) async {
        if let refresh = refreshes[login] {
            _ = try? await refresh.value
            return
        }
        guard let signIn = try? storage.all().first(where: { $0.login == login }), signIn.token.accessToken == accessToken else { return }
        _ = try? await startRefresh(signIn).value
    }

    private func startRefresh(_ signIn: SignIn) -> Task<String, any Error> {
        let refresh = Task { try await self.refresh(signIn) }
        refreshes[signIn.login] = refresh
        return refresh
    }

    private func refresh(_ signIn: SignIn) async throws -> String {
        defer { refreshes[signIn.login] = nil }

        switch DeviceSignIn.step(afterRefresh: try await DeviceSignIn.refresh(signIn.token.refreshToken, session: session, now: now)) {
        case .save(let token):
            // The user may have signed out while the refresh request was in flight. Saving the new
            // pair would sign them back in.
            guard try storage.all().contains(where: { $0.login == signIn.login }) else { throw GitHubError.signedOut }
            var refreshed = signIn
            refreshed.token = token
            try storage.save(refreshed)

            DeviceSignIn.log.notice("refreshed the tokens of \(signIn.login, privacy: .public)")
            return token.accessToken
        case .signOut:
            try end(signIn, because: "GitHub rejected the refresh token")
            throw GitHubError.signedOut
        case .keep(let error):
            DeviceSignIn.log.error("couldn't refresh the tokens of \(signIn.login, privacy: .public): \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    private func end(_ signIn: SignIn, because reason: String) throws {
        try storage.remove(login: signIn.login)
        signedOut.yield(signIn.login)

        DeviceSignIn.log.notice("signed out \(signIn.login, privacy: .public): \(reason, privacy: .public)")
    }
}
