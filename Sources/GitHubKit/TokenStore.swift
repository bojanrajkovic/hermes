import Foundation
import Security

/// A GitHub user signed in on this device through device sign-in, with their tokens.
public struct SignIn: Sendable, Equatable, Codable, Identifiable {
    public let login: String
    /// GitHub's numeric ID of the user. Nil for a sign-in that an earlier version of the app stored,
    /// until `TokenStore.addMissingUserIDs()` loads the ID.
    public var userID: Int?
    /// The display name. Nil when the user has not set one.
    public let name: String?
    public let avatarURL: URL
    public var token: UserToken

    public var id: String { login }

    public init(login: String, userID: Int?, name: String?, avatarURL: URL, token: UserToken) {
        self.login = login
        self.userID = userID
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
///
/// On iOS, the items are in a Keychain access group that the app shares with its notification
/// extension, so the extension can load a pull request as the user.
public struct KeychainStorage: SignInStorage {
    public init() {}

    /// A query for every sign-in's item, in any access group.
    private static var anyGroup: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.coderinserepeat.hermes.github"]
    }

    /// A query for every sign-in's item.
    private static var items: [CFString: Any] {
        #if os(iOS)
        anyGroup.merging([kSecAttrAccessGroup: sharedGroup]) { _, new in new }
        #else
        anyGroup
        #endif
    }

    #if os(iOS)
    /// The access group that the app and the extension share. The group's name starts with the team's ID,
    /// so each target's Info.plist has the whole name. Xcode fills in the ID.
    private static var sharedGroup: String { Bundle.main.object(forInfoDictionaryKey: "HermesKeychainGroup") as! String }

    /// Moves the sign-ins that an earlier version of the app stored outside the shared group into it.
    /// Only the app can do this, because the extension can't read the old items. Call it at launch,
    /// before the first read.
    public static func moveToSharedGroup() {
        var found: CFTypeRef?
        let query = anyGroup.merging([kSecReturnAttributes: true, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitAll]) { _, new in new }
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return }

        for old in found as? [[CFString: Any]] ?? [] {
            guard let group = old[kSecAttrAccessGroup] as? String, group != sharedGroup,
                  let login = old[kSecAttrAccount] as? String, let data = old[kSecValueData] as? Data
            else { continue }
            let copy = item(login).merging([
                kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            ]) { _, new in new }
            let status = SecItemAdd(copy as CFDictionary, nil)
            // If iOS ended the app between an earlier add and its delete, the group already contains a copy.
            guard status == errSecSuccess || status == errSecDuplicateItem else {
                DeviceSignIn.log.error("couldn't move the sign-in of \(login, privacy: .public): \(KeychainError(status: status).localizedDescription, privacy: .public)")
                continue
            }
            SecItemDelete(anyGroup.merging([kSecAttrAccount: login, kSecAttrAccessGroup: group]) { _, new in new } as CFDictionary)
            DeviceSignIn.log.notice("moved the sign-in of \(login, privacy: .public) to the shared Keychain group")
        }
    }
    #endif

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
/// returns the new access token. On iOS, the notification extension has a store too, so each
/// refresh holds a lock that the two processes share.
public actor TokenStore {
    private let storage: any SignInStorage
    private let session: URLSession
    private let lock: FileLock?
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
        self.init(storage: storage, session: session, lock: .tokenRefresh, now: now)
    }

    /// - Parameter lock: The lock that the store holds during each refresh. Nil when no other process refreshes these tokens.
    init(storage: any SignInStorage, session: URLSession, lock: FileLock?, now: @escaping @Sendable () -> Date) {
        self.storage = storage
        self.session = session
        self.lock = lock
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

        guard signIn.token.freshness(now: now()) != .usable else { return signIn.token.accessToken }
        return try await startRefresh(of: login, rejected: nil).value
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
        _ = try? await startRefresh(of: login, rejected: accessToken).value
    }

    /// Loads the ID of each user whose sign-in doesn't have one, and saves it. A user whose
    /// request fails keeps a sign-in without an ID.
    public func addMissingUserIDs() async {
        for signIn in (try? storage.all()) ?? [] where signIn.userID == nil {
            let client = GitHubClient(session: session, login: signIn.login, tokens: self)
            guard let user = try? await client.get("/user", as: RESTUser.self) else { continue }
            // Reads the sign-in again under the lock, because another process can replace its tokens at any time.
            try? await locked {
                guard var current = try storage.all().first(where: { $0.login == signIn.login }) else { return }
                current.userID = user.id
                try storage.save(current)
            }
        }
    }

    private func startRefresh(of login: String, rejected: String?) -> Task<String, any Error> {
        let refresh = Task {
            defer { refreshes[login] = nil }
            return try await locked { try await self.refresh(login, rejected: rejected) }
        }
        refreshes[login] = refresh
        return refresh
    }

    private func locked<T>(_ body: () async throws -> T) async throws -> T {
        if let lock { try await lock.withLock(body) } else { try await body() }
    }

    /// What a refresh does once it holds the lock.
    enum LockedStep: Equatable {
        /// Return this access token. Another process refreshed the tokens during the wait for the lock.
        case use(String)
        /// Send the sign-in's refresh token to GitHub.
        case refresh(SignIn)
        /// The refresh token has expired, so sign the user out.
        case expired(SignIn)
        /// The user signed out.
        case signedOut
    }

    /// Decides whether the tokens still need a refresh.
    ///
    /// - Parameters:
    ///   - stored: The user's sign-in, read while the store holds the lock.
    ///   - rejected: The access token that GitHub rejected. Nil when the store refreshes the tokens because of their age.
    static func step(stored: SignIn?, rejected: String?, now: Date) -> LockedStep {
        guard let stored else { return .signedOut }
        switch stored.token.freshness(now: now) {
        case .usable where stored.token.accessToken != rejected: return .use(stored.token.accessToken)
        case .usable, .needsRefresh: return .refresh(stored)
        case .expired: return .expired(stored)
        }
    }

    /// Refreshes a user's tokens and returns the new access token. The caller holds the lock.
    private func refresh(_ login: String, rejected: String?) async throws -> String {
        let signIn: SignIn
        switch Self.step(stored: try storage.all().first { $0.login == login }, rejected: rejected, now: now()) {
        case .use(let accessToken):
            return accessToken
        case .signedOut:
            throw GitHubError.signedOut
        case .expired(let expired):
            try end(expired, because: "the refresh token expired")
            throw GitHubError.signedOut
        case .refresh(let stored):
            signIn = stored
        }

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
