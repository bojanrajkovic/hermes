import Foundation
import GitHubKit
import os

/// Stores sign-ins in memory. Tests use it in place of `KeychainStorage`.
public final class MemoryStorage: SignInStorage {
    private let signIns: OSAllocatedUnfairLock<[String: SignIn]>

    public init(_ signIns: [SignIn] = []) {
        self.signIns = OSAllocatedUnfairLock(initialState: Dictionary(uniqueKeysWithValues: signIns.map { ($0.login, $0) }))
    }

    public func all() -> [SignIn] { signIns.withLock { Array($0.values) } }
    public func save(_ signIn: SignIn) { signIns.withLock { $0[signIn.login] = signIn } }
    public func remove(login: String) { signIns.withLock { $0[login] = nil } }
}

/// Returns a sign-in whose access token expires `expiresIn` seconds after `now`, and whose
/// refresh token expires `refreshExpiresIn` seconds after `now`.
public func signIn(
    _ login: String, userID: Int? = 1, expiresIn: TimeInterval = 8 * 3600, refreshExpiresIn: TimeInterval = 184 * 86400,
    now: Date = .now
) -> SignIn {
    SignIn(
        login: login, userID: userID, name: nil, avatarURL: URL(string: "https://example.com/\(login).png")!,
        token: UserToken(
            accessToken: "access-\(login)", accessTokenExpiresAt: now.addingTimeInterval(expiresIn),
            refreshToken: "refresh-\(login)", refreshTokenExpiresAt: now.addingTimeInterval(refreshExpiresIn)
        )
    )
}
