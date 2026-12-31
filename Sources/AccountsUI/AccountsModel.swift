import Foundation
import GitHubKit
import Observation
import os

/// The GitHub users signed in on this device, which one the app shows, and the
/// sign-in in progress.
@Observable @MainActor
public final class AccountsModel {
    /// A device sign-in, from the tap on "Sign In" until the user is signed in.
    public enum Attempt: Sendable, Equatable {
        case requestingCode
        /// The user has the code and hasn't approved it on GitHub yet.
        case waiting(DeviceCode)
        /// The user approved the code, and the app is loading their profile.
        case loadingProfile
        /// The sign-in failed. `message` says why.
        case failed(message: String)
    }

    /// The signed-in users. The model sorts them by login.
    public private(set) var signIns: [SignIn] = []
    /// The login of the user that the app shows. Nil when nobody is signed in.
    public private(set) var currentLogin: String? {
        didSet {
            defaults.set(currentLogin, forKey: Self.currentLoginKey)
            client = currentLogin.map(client(for:))
        }
    }
    /// A client that sends requests as the current user. Nil when nobody is signed in.
    public private(set) var client: GitHubClient?
    /// The sign-in in progress, or nil when no sign-in is running.
    public private(set) var attempt: Attempt?

    public var current: SignIn? { signIns.first { $0.login == currentLogin } }

    /// Called with a user's login after `signOut(_:)` removes that user. The model doesn't call it when GitHub ends a
    /// sign-in, because the user didn't choose to sign out and will probably sign in again.
    @ObservationIgnored public var onSignOut: (String) -> Void = { _ in }

    private let storage: any SignInStorage
    private let tokens: TokenStore
    private let session: URLSession
    private let defaults: UserDefaults
    private var signingIn: Task<Void, Never>?
    /// The tokens that GitHub sent after the user approved a code. The model keeps them here until
    /// the profile loads, because the Keychain stores tokens under the user's login, and the
    /// profile contains the login.
    private var approvedToken: UserToken?
    private static let currentLoginKey = "currentLogin"
    private static let log = Logger(subsystem: "com.coderinserepeat.hermes", category: "sign-in")

    /// - Parameters:
    ///   - storage: Stores the sign-ins between launches.
    ///   - session: Sends every request to GitHub.
    ///   - defaults: Stores the login of the user that the app shows.
    public init(storage: any SignInStorage = KeychainStorage(), session: URLSession = .shared, defaults: UserDefaults = .standard) {
        self.storage = storage
        self.session = session
        self.defaults = defaults
        tokens = TokenStore(storage: storage, session: session)
        reload(showing: defaults.string(forKey: Self.currentLoginKey))

        // The store signs a user out when GitHub rejects their refresh token.
        Task { [weak self, signOuts = tokens.signOuts] in
            for await _ in signOuts { self?.reload() }
        }
    }

    /// Starts a device sign-in. Cancels the sign-in in progress, if there is one. If the
    /// last attempt failed after the user approved the code, reuses that attempt's tokens and sends
    /// only the profile request.
    public func startSignIn() {
        signingIn?.cancel()
        attempt = approvedToken == nil ? .requestingCode : .loadingProfile
        signingIn = Task {
            do {
                let token: UserToken
                if let approvedToken {
                    token = approvedToken
                } else {
                    let code = try await DeviceSignIn.requestCode(session: session)
                    try Task.checkCancellation()
                    attempt = .waiting(code)
                    token = try await DeviceSignIn.token(for: code, session: session)
                    try Task.checkCancellation()
                    approvedToken = token
                    attempt = .loadingProfile
                }
                let signIn = try await DeviceSignIn.signIn(with: token, session: session)
                try await tokens.add(signIn)
                approvedToken = nil

                reload(showing: signIn.login)
                // After a cancel, `cancelSignIn()` or a newer `startSignIn()` has already set `attempt`.
                if !Task.isCancelled { attempt = nil }
            } catch {
                guard !Task.isCancelled else { return }
                // GitHub rejected the approved tokens, so the next attempt needs a new code.
                if case GitHubError.http(status: 401, _) = error { approvedToken = nil }
                attempt = .failed(message: Self.message(for: error))
            }
        }
    }

    /// Cancels the sign-in in progress, which closes the sign-in sheet.
    public func cancelSignIn() {
        signingIn?.cancel()
        approvedToken = nil
        attempt = nil
    }

    /// Creates a client that sends requests as the signed-in user `login`.
    public func client(for login: String) -> GitHubClient {
        GitHubClient(session: session, login: login, tokens: tokens)
    }

    /// Makes `login` the current user.
    public func show(_ login: String) {
        reload(showing: login)
    }

    /// Removes a user's tokens from this device. If that user was the current user, the app
    /// shows the next signed-in user, or the signed-out screen if nobody else is signed in.
    public func signOut(_ login: String) async {
        try? await tokens.signOut(login)
        reload()
        // The user is still signed in if the Keychain didn't delete the tokens.
        if !signIns.contains(where: { $0.login == login }) { onSignOut(login) }
    }

    /// Refreshes the current user's tokens when they are about to expire. The app calls
    /// this when it comes to the front, so a user whose refresh token stopped working
    /// sees the signed-out screen before a request fails.
    ///
    /// It reads the sign-ins again first. The notification extension can sign a user out, and the read
    /// at launch fails when iOS starts the app in the background before the user first unlocks the device.
    public func refreshCurrent() async {
        reload()
        guard let currentLogin else { return }
        _ = try? await tokens.accessToken(for: currentLogin)
    }

    /// Loads the missing user IDs of sign-ins that an earlier version of the app stored. A push identifies its
    /// user by a hash of the ID.
    public func loadMissingUserIDs() async {
        guard signIns.contains(where: { $0.userID == nil }) else { return }
        await tokens.addMissingUserIDs()
        reload()
    }

    /// Reads the sign-ins again. Shows `preferred` when that user is signed in, and the
    /// first signed-in user otherwise. When the read fails, the model logs the error and
    /// leaves `signIns` and `currentLogin` unchanged.
    private func reload(showing preferred: String?) {
        let stored: [SignIn]
        do {
            stored = try storage.all()
        } catch {
            Self.log.error("couldn't read the sign-ins: \(error.localizedDescription, privacy: .public)")
            return
        }
        signIns = stored.sorted { $0.login.localizedStandardCompare($1.login) == .orderedAscending }
        let shown = signIns.contains { $0.login == preferred } ? preferred : signIns.first?.login
        if shown != currentLogin { currentLogin = shown }
    }

    private func reload() { reload(showing: currentLogin ?? defaults.string(forKey: Self.currentLoginKey)) }

    /// Returns the sentence that the sign-in sheet shows for a failed sign-in.
    static func message(for error: any Error) -> String {
        switch error {
        case DeviceSignInError.codeExpired:
            "The code expired before you entered it on GitHub."
        case DeviceSignInError.denied:
            "You cancelled the sign-in on GitHub."
        default:
            describe(error)
        }
    }
}
