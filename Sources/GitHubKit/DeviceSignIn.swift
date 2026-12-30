import Foundation
import os

/// A code that GitHub issued for one device sign-in. The user enters `userCode` at
/// `verificationURL` to approve the sign-in.
public struct DeviceCode: Sendable, Equatable {
    /// The code that identifies this sign-in when Hermes requests the token. The user never sees it.
    let deviceCode: String
    /// The code that the user enters on GitHub, such as `WDJB-MJHT`.
    public let userCode: String
    /// The page where the user enters the code.
    public let verificationURL: URL
    /// When GitHub stops accepting the code.
    public let expiresAt: Date
    /// The minimum number of seconds between two requests for the token.
    public let interval: Int

    public init(deviceCode: String, userCode: String, verificationURL: URL, expiresAt: Date, interval: Int) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURL = verificationURL
        self.expiresAt = expiresAt
        self.interval = interval
    }

    /// Decodes GitHub's answer to a request for a device code.
    ///
    /// - Parameter now: When the answer arrived. `expiresAt` is this time plus the code's lifetime.
    /// - Throws: `GitHubError.decoding` when the answer isn't a device code.
    init(answer: Data, now: Date) throws {
        struct Body: Decodable {
            let deviceCode: String
            let userCode: String
            let verificationUri: URL
            let expiresIn: Int
            let interval: Int
        }
        let body = try decodeOAuth(Body.self, from: answer)
        self.init(
            deviceCode: body.deviceCode, userCode: body.userCode, verificationURL: body.verificationUri,
            expiresAt: now.addingTimeInterval(TimeInterval(body.expiresIn)), interval: body.interval
        )
    }
}

/// The pair of tokens that GitHub issues for a signed-in user. The access token
/// authenticates API requests for about eight hours. GitHub accepts the refresh
/// token once, in exchange for the next pair.
public struct UserToken: Sendable, Equatable, Codable {
    public let accessToken: String
    public let accessTokenExpiresAt: Date
    public let refreshToken: String
    public let refreshTokenExpiresAt: Date

    public init(accessToken: String, accessTokenExpiresAt: Date, refreshToken: String, refreshTokenExpiresAt: Date) {
        self.accessToken = accessToken
        self.accessTokenExpiresAt = accessTokenExpiresAt
        self.refreshToken = refreshToken
        self.refreshTokenExpiresAt = refreshTokenExpiresAt
    }

    /// The state of a token pair at a given time.
    public enum Freshness: Sendable, Equatable {
        /// The access token works.
        case usable
        /// The access token has expired or is about to. The refresh token still works.
        case needsRefresh
        /// Both tokens have expired, so the user has to sign in again.
        case expired
    }

    /// `TokenStore` replaces the access token this many seconds before it expires, so
    /// a request sent with the token finishes before the token expires.
    static let refreshMargin: TimeInterval = 5 * 60

    public func freshness(now: Date) -> Freshness {
        if now < accessTokenExpiresAt.addingTimeInterval(-Self.refreshMargin) { return .usable }
        return now < refreshTokenExpiresAt ? .needsRefresh : .expired
    }
}

/// GitHub's answer to a request for a token: a token pair, or an OAuth error.
/// GitHub sends either one with HTTP 200.
public enum TokenAnswer: Sendable, Equatable {
    case token(UserToken)
    /// - Parameters:
    ///   - code: GitHub's error code, such as `authorization_pending`.
    ///   - description: GitHub's description of the error.
    ///   - interval: The new polling interval in seconds, which GitHub sends with `slow_down`.
    case error(code: String, description: String, interval: Int?)

    /// Decodes the answer.
    ///
    /// - Parameter now: When the answer arrived. Each token's expiry time is this time plus
    ///   the token's lifetime.
    /// - Throws: `GitHubError.decoding` when the answer is neither an error nor a
    ///   token pair with both expiry times. For an OAuth App with "Expire user access
    ///   tokens" turned off, GitHub sends a token without expiry times.
    init(answer: Data, now: Date) throws {
        struct Failure: Decodable {
            let error: String
            let errorDescription: String?
            let interval: Int?
        }
        struct Pair: Decodable {
            let accessToken: String
            let expiresIn: Int
            let refreshToken: String
            let refreshTokenExpiresIn: Int
        }
        if let failure = try? decodeOAuth(Failure.self, from: answer) {
            self = .error(code: failure.error, description: failure.errorDescription ?? failure.error, interval: failure.interval)
            return
        }
        let pair = try decodeOAuth(Pair.self, from: answer)
        self = .token(UserToken(
            accessToken: pair.accessToken, accessTokenExpiresAt: now.addingTimeInterval(TimeInterval(pair.expiresIn)),
            refreshToken: pair.refreshToken, refreshTokenExpiresAt: now.addingTimeInterval(TimeInterval(pair.refreshTokenExpiresIn))
        ))
    }
}

/// Why a device sign-in or a token refresh ended without a token.
public enum DeviceSignInError: Error, Sendable, Equatable {
    /// The user didn't enter the code before it expired.
    case codeExpired
    /// The user cancelled the sign-in on GitHub.
    case denied
    /// GitHub rejected the request for another reason, for example because device sign-in
    /// is turned off for the OAuth App. `description` is GitHub's description of the error.
    case rejected(code: String, description: String)
}

/// GitHub's device sign-in for Hermes's OAuth App: the app shows a code, the user
/// approves it on github.com, and GitHub answers a poll with the user's tokens.
/// Device sign-in and its token refreshes need only the client ID, so the app ships
/// without a client secret.
public enum DeviceSignIn {
    /// The OAuth App's client ID. GitHub treats it as public.
    public static let clientID = "Ov23lioTF1oEWTeEvICk"
    /// `repo` and `read:org` are the scopes that `gh` requests. `workflow` lets Hermes re-run jobs.
    static let scopes = "repo read:org workflow"

    /// Requests a code from GitHub to show the user.
    ///
    /// - Throws:
    ///   - `DeviceSignInError.rejected` when GitHub rejects the request.
    ///   - `GitHubError.http` or `GitHubError.decoding` when GitHub's answer is neither a code
    ///     nor an OAuth error.
    ///   - `URLError` when the request fails.
    public static func requestCode(session: URLSession = .shared) async throws -> DeviceCode {
        let answer = try await post("login/device/code", ["client_id": clientID, "scope": scopes], session: session)
        if case .error(let code, let description, _) = try? TokenAnswer(answer: answer, now: .now) {
            throw DeviceSignInError.rejected(code: code, description: description)
        }
        let code = try DeviceCode(answer: answer, now: .now)
        log.notice("got a device code; polling every \(code.interval, privacy: .public) s")
        return code
    }

    /// Polls GitHub until the user approves the code, then returns their tokens.
    ///
    /// A poll fails when the network is down or GitHub returns an HTTP error. A failed poll
    /// counts as "not yet", and the function polls again, because iOS often suspends the app
    /// while the user approves the code in a browser.
    ///
    /// - Parameters:
    ///   - sleep: Waits the given number of seconds. Tests replace it.
    ///   - now: The current time. Tests replace it.
    /// - Throws:
    ///   - `DeviceSignInError` when the sign-in ends without a token.
    ///   - `GitHubError.decoding` when GitHub's answer is neither a token pair nor an OAuth error.
    ///   - `CancellationError` when the task is cancelled.
    public static func token(
        for code: DeviceCode,
        session: URLSession = .shared,
        sleep: @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        now: @Sendable () -> Date = { .now }
    ) async throws -> UserToken {
        var interval = code.interval
        while true {
            try await sleep(interval)

            var answer: TokenAnswer?
            do {
                answer = try await requestToken(
                    ["device_code": code.deviceCode, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"],
                    session: session, now: now
                )
            } catch let error as URLError {
                log.notice("poll failed: \(error.localizedDescription, privacy: .public)")
            } catch GitHubError.http(let status, _) {
                log.notice("poll returned HTTP \(status, privacy: .public)")
            }

            switch step(after: answer, interval: interval, codeExpiresAt: code.expiresAt, now: now()) {
            case .signedIn(let token):
                log.notice("the user approved the sign-in")
                return token
            case .poll(let seconds):
                interval = seconds
            case .failed(let error):
                log.notice("sign-in ended: \(String(describing: error), privacy: .public)")
                throw error
            }
        }
    }

    /// What `token(for:)` does after a poll.
    public enum PollStep: Sendable, Equatable {
        case signedIn(UserToken)
        /// Poll again after this many seconds.
        case poll(afterSeconds: Int)
        case failed(DeviceSignInError)
    }

    /// Decides what follows a poll.
    ///
    /// - Parameters:
    ///   - answer: GitHub's answer, or nil when the poll failed.
    ///   - interval: The seconds waited before this poll.
    ///   - codeExpiresAt: When the device code expires.
    public static func step(after answer: TokenAnswer?, interval: Int, codeExpiresAt: Date, now: Date) -> PollStep {
        switch answer {
        case .token(let token):
            .signedIn(token)
        case .error("authorization_pending", _, _):
            .poll(afterSeconds: interval)
        // GitHub adds 5 seconds to the interval for each poll that came too soon, and sends the new interval.
        case .error("slow_down", _, let slower):
            .poll(afterSeconds: slower ?? interval + 5)
        case .error("expired_token", _, _):
            .failed(.codeExpired)
        case .error("access_denied", _, _):
            .failed(.denied)
        case .error(let code, let description, _):
            .failed(.rejected(code: code, description: description))
        // GitHub returns `expired_token` to a poll sent after the code expires. A failed poll
        // never receives that error, so this case compares `now` with `codeExpiresAt`.
        case nil:
            now < codeExpiresAt ? .poll(afterSeconds: interval) : .failed(.codeExpired)
        }
    }

    /// Loads the profile of the user that `token` belongs to, and returns a `SignIn` with
    /// that profile and the token.
    ///
    /// - Throws: The errors that `GitHubClient.get(_:as:)` throws.
    public static func signIn(with token: UserToken, session: URLSession = .shared) async throws -> SignIn {
        let user = try await GitHubClient(session: session, token: { token.accessToken }).get("/user", as: RESTUser.self)
        return SignIn(login: user.login, userID: user.id, name: user.name, avatarURL: user.avatar_url, token: token)
    }

    /// Exchanges a refresh token for the next token pair. GitHub accepts a refresh token once.
    ///
    /// - Parameter now: Returns the current time. Each new token's expiry time is that time
    ///   plus the token's lifetime.
    /// - Throws: `GitHubError.http` when GitHub answers with an HTTP error, and `URLError`
    ///   when the request fails. Neither error indicates whether GitHub accepted the
    ///   refresh token.
    static func refresh(_ refreshToken: String, session: URLSession, now: @Sendable () -> Date) async throws -> TokenAnswer {
        try await requestToken(["refresh_token": refreshToken, "grant_type": "refresh_token"], session: session, now: now)
    }

    /// What `TokenStore` does after GitHub responds to a refresh.
    enum RefreshStep: Sendable, Equatable {
        case save(UserToken)
        /// The refresh token no longer works, so the user has to sign in again.
        case signOut
        /// Keep the stored tokens and throw this error. The next request tries the refresh again.
        case keep(DeviceSignInError)
    }

    /// Decides whether the store saves the new tokens, signs the user out, or keeps the old
    /// tokens. GitHub returns `bad_refresh_token` when the refresh token is invalid or expired.
    /// After any other error, the refresh token may still work.
    static func step(afterRefresh answer: TokenAnswer) -> RefreshStep {
        switch answer {
        case .token(let token): .save(token)
        case .error("bad_refresh_token", _, _): .signOut
        case .error(let code, let description, _): .keep(.rejected(code: code, description: description))
        }
    }

    private static func requestToken(_ form: [String: String], session: URLSession, now: @Sendable () -> Date) async throws -> TokenAnswer {
        let answer = try await post("login/oauth/access_token", form.merging(["client_id": clientID]) { old, _ in old }, session: session)
        return try TokenAnswer(answer: answer, now: now())
    }

    /// Sends a form to github.com and returns the JSON answer.
    private static func post(_ path: String, _ form: [String: String], session: URLSession) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://github.com")!.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Hermes", forHTTPHeaderField: "User-Agent")
        var body = URLComponents()
        body.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" unencoded, and a server decodes "+" in a form body as a space.
        request.httpBody = Data((body.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)

        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw GitHubError.http(status: status, message: "") }
        return data
    }

    /// To watch this log, run `log stream --predicate 'subsystem == "com.coderinserepeat.hermes" AND category == "sign-in"'`.
    static let log = Logger(subsystem: "com.coderinserepeat.hermes", category: "sign-in")
}

/// Decodes a JSON answer from one of GitHub's OAuth endpoints. The answer's keys are in snake case.
private func decodeOAuth<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    do {
        return try decoder.decode(type, from: data)
    } catch {
        throw GitHubError.decoding(description: String(describing: error))
    }
}
