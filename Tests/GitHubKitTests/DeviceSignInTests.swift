import Foundation
import os
import Testing
import TestSupport
@testable import GitHubKit

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func token(_ name: String = "new") -> UserToken {
    UserToken(
        accessToken: "access-\(name)", accessTokenExpiresAt: now.addingTimeInterval(28800),
        refreshToken: "refresh-\(name)", refreshTokenExpiresAt: now.addingTimeInterval(15_897_600)
    )
}

private func tokenJSON(_ name: String = "new") -> String {
    """
    {"access_token": "access-\(name)", "expires_in": 28800, "refresh_token": "refresh-\(name)",
     "refresh_token_expires_in": 15897600, "token_type": "bearer", "scope": "read:org,repo,workflow"}
    """
}

private func errorJSON(_ code: String, interval: Int? = nil) -> String {
    #"{"error": "\#(code)", "error_description": "About \#(code).", "error_uri": "https://docs.github.com"\#(interval.map { #", "interval": \#($0)"# } ?? "")}"#
}

struct DeviceSignInDecisionTests {
    private func step(after answer: TokenAnswer?, interval: Int = 5, at time: Date = now) -> DeviceSignIn.PollStep {
        DeviceSignIn.step(after: answer, interval: interval, codeExpiresAt: now.addingTimeInterval(900), now: time)
    }

    private func error(_ code: String, interval: Int? = nil) -> TokenAnswer {
        .error(code: code, description: "About \(code).", interval: interval)
    }

    @Test func aTokenEndsThePolling() {
        #expect(step(after: .token(token())) == .signedIn(token()))
    }

    @Test func pollingContinuesAtTheSameIntervalWhileAuthorizationIsPending() {
        #expect(step(after: error("authorization_pending"), interval: 7) == .poll(afterSeconds: 7))
    }

    @Test func afterSlowDownPollingUsesTheIntervalThatGitHubSends() {
        #expect(step(after: error("slow_down", interval: 12)) == .poll(afterSeconds: 12))
    }

    @Test func slowDownWithoutAnIntervalAddsFiveSeconds() {
        #expect(step(after: error("slow_down"), interval: 10) == .poll(afterSeconds: 15))
    }

    @Test func anExpiredCodeStopsThePolling() {
        #expect(step(after: error("expired_token")) == .failed(.codeExpired))
    }

    @Test func aCancelledSignInStopsThePolling() {
        #expect(step(after: error("access_denied")) == .failed(.denied))
    }

    @Test func anyOtherErrorStopsThePollingWithGitHubsDescription() {
        #expect(step(after: error("device_flow_disabled"))
            == .failed(.rejected(code: "device_flow_disabled", description: "About device_flow_disabled.")))
    }

    @Test func pollingContinuesAfterAFailedPollUntilTheCodeExpires() {
        #expect(step(after: nil, at: now.addingTimeInterval(899)) == .poll(afterSeconds: 5))
        #expect(step(after: nil, at: now.addingTimeInterval(900)) == .failed(.codeExpired))
    }

    @Test func aRefreshSignsTheUserOutOnlyWhenGitHubRejectsTheRefreshToken() {
        #expect(DeviceSignIn.step(afterRefresh: .token(token())) == .save(token()))
        #expect(DeviceSignIn.step(afterRefresh: error("bad_refresh_token")) == .signOut)
        for code in ["incorrect_client_credentials", "unverified_user_email", "slow_down", "an_unknown_error"] {
            #expect(DeviceSignIn.step(afterRefresh: error(code)) == .keep(.rejected(code: code, description: "About \(code).")))
        }
    }

    @Test func aTokenIsUsableUntilFiveMinutesBeforeItExpires() {
        let token = token()
        #expect(token.freshness(now: now.addingTimeInterval(28800 - 301)) == .usable)
        #expect(token.freshness(now: now.addingTimeInterval(28800 - 300)) == .needsRefresh)
        #expect(token.freshness(now: now.addingTimeInterval(28800 + 60)) == .needsRefresh)
    }

    @Test func aTokenPairIsExpiredOnceItsRefreshTokenExpires() {
        #expect(token().freshness(now: now.addingTimeInterval(15_897_600 - 1)) == .needsRefresh)
        #expect(token().freshness(now: now.addingTimeInterval(15_897_600)) == .expired)
    }

    @Test func aTokenAnswerDecodesToExpiryTimesCountedFromNow() throws {
        #expect(try TokenAnswer(answer: Data(tokenJSON().utf8), now: now) == .token(token()))
    }

    @Test func anErrorAnswerDecodesWithItsInterval() throws {
        #expect(try TokenAnswer(answer: Data(errorJSON("slow_down", interval: 10).utf8), now: now)
            == .error(code: "slow_down", description: "About slow_down.", interval: 10))
        #expect(try TokenAnswer(answer: Data(errorJSON("authorization_pending").utf8), now: now)
            == .error(code: "authorization_pending", description: "About authorization_pending.", interval: nil))
    }

    @Test func aTokenThatDoesNotExpireFailsToDecode() {
        let answer = Data(#"{"access_token": "gho_x", "token_type": "bearer", "scope": "repo"}"#.utf8)
        #expect(throws: GitHubError.self) { try TokenAnswer(answer: answer, now: now) }
    }

    @Test func aDeviceCodeDecodesToAnExpiryTimeCountedFromNow() throws {
        let answer = Data("""
            {"device_code": "3584d83530557fdd1f46af8289938c8ef79f9dc5", "user_code": "WDJB-MJHT",
             "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 5}
            """.utf8)
        #expect(try DeviceCode(answer: answer, now: now) == DeviceCode(
            deviceCode: "3584d83530557fdd1f46af8289938c8ef79f9dc5", userCode: "WDJB-MJHT",
            verificationURL: URL(string: "https://github.com/login/device")!, expiresAt: now.addingTimeInterval(900), interval: 5
        ))
    }
}

/// Records the number of seconds that `DeviceSignIn.token(for:)` waited before each poll.
private actor Waits {
    private(set) var seconds: [Int] = []
    func add(_ wait: Int) { seconds.append(wait) }
}

// These tests share `StubProtocol`'s static state with `ClientTests`, so they run in its
// serialized suite.
extension ClientTests {
    private func stub(_ respond: @escaping @Sendable (StubProtocol.Recorded) -> StubProtocol.Response) -> URLSession {
        StubProtocol.requests.withLock { $0 = [] }
        StubProtocol.respond.withLock { $0 = respond }
        return StubProtocol.session()
    }

    private var requests: [StubProtocol.Recorded] { StubProtocol.requests.withLock { $0 } }

    private func tokenStore(_ signIns: [SignIn], session: URLSession) -> (TokenStore, MemoryStorage) {
        let storage = MemoryStorage(signIns)
        return (TokenStore(storage: storage, session: session, now: { now }), storage)
    }

    @Test func requestingACodeSendsTheClientIDAndTheScopes() async throws {
        let session = stub { _ in
            .init(body: #"{"device_code": "d", "user_code": "WDJB-MJHT", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 5}"#)
        }

        let code = try await DeviceSignIn.requestCode(session: session)

        #expect(code.userCode == "WDJB-MJHT")
        #expect(requests.map(\.path) == ["/login/device/code"])
        #expect(requests.first?.body == "client_id=Ov23lioTF1oEWTeEvICk&scope=repo%20read:org%20workflow")
    }

    @Test func pollingWaitsForTheIntervalThatGitHubSendsUntilTheUserApproves() async throws {
        let answers = OSAllocatedUnfairLock(initialState: [
            StubProtocol.Response(body: errorJSON("authorization_pending")),
            .init(body: errorJSON("slow_down", interval: 10)),
            // An HTTP error counts as "not yet".
            .init(status: 503),
            .init(body: tokenJSON()),
        ])
        let session = stub { _ in answers.withLock { $0.removeFirst() } }
        let code = DeviceCode(
            deviceCode: "device", userCode: "WDJB-MJHT", verificationURL: URL(string: "https://github.com/login/device")!,
            expiresAt: .distantFuture, interval: 5
        )
        let waits = Waits()

        let token = try await DeviceSignIn.token(for: code, session: session, sleep: { await waits.add($0) })

        #expect(token.accessToken == "access-new")
        #expect(await waits.seconds == [5, 5, 10, 10])
        #expect(requests.map(\.path) == Array(repeating: "/login/oauth/access_token", count: 4))
        #expect(requests.first?.body
            == "client_id=Ov23lioTF1oEWTeEvICk&device_code=device&grant_type=urn:ietf:params:oauth:grant-type:device_code")
    }

    @Test func pollingStopsWhenTheUserCancelsOnGitHub() async {
        let session = stub { _ in .init(body: errorJSON("access_denied")) }
        let code = DeviceCode(
            deviceCode: "device", userCode: "WDJB-MJHT", verificationURL: URL(string: "https://github.com/login/device")!,
            expiresAt: .distantFuture, interval: 5
        )

        await #expect(throws: DeviceSignInError.denied) {
            try await DeviceSignIn.token(for: code, session: session, sleep: { _ in })
        }
    }

    @Test func aNewTokenPairBecomesASignInWithTheUsersProfile() async throws {
        let session = stub { _ in
            .init(body: #"{"id": 583231, "login": "octocat", "name": "The Octocat", "avatar_url": "https://example.com/octocat.png", "html_url": "https://github.com/octocat"}"#)
        }

        let signIn = try await DeviceSignIn.signIn(with: token(), session: session)

        #expect(signIn == SignIn(login: "octocat", userID: 583231, name: "The Octocat", avatarURL: URL(string: "https://example.com/octocat.png")!, token: token()))
        #expect(requests.first?.authorization == "Bearer access-new")
    }

    // MARK: Token store

    @Test func aFreshTokenIsReturnedWithoutARequest() async throws {
        let (store, _) = tokenStore([signIn("octocat", now: now)], session: stub { _ in .init(status: 500) })

        #expect(try await store.accessToken(for: "octocat") == "access-octocat")
        #expect(requests.isEmpty)
    }

    @Test func aTokenAboutToExpireIsRefreshedAndSavedBeforeItIsReturned() async throws {
        let (store, storage) = tokenStore([signIn("octocat", expiresIn: 60, now: now)], session: stub { _ in .init(body: tokenJSON()) })

        #expect(try await store.accessToken(for: "octocat") == "access-new")
        #expect(storage.all().map(\.token.refreshToken) == ["refresh-new"])
        // The body omits a client secret, because GitHub doesn't require one to refresh a token from
        // device sign-in.
        #expect(requests.map(\.body) == ["client_id=Ov23lioTF1oEWTeEvICk&grant_type=refresh_token&refresh_token=refresh-octocat"])
    }

    @Test func concurrentCallersShareOneRefresh() async throws {
        let (store, _) = tokenStore([signIn("octocat", expiresIn: 60, now: now)], session: stub { _ in
            Thread.sleep(forTimeInterval: 0.05)
            return .init(body: tokenJSON())
        })

        async let first = store.accessToken(for: "octocat")
        async let second = store.accessToken(for: "octocat")
        async let third = store.accessToken(for: "octocat")

        #expect(try await [first, second, third] == ["access-new", "access-new", "access-new"])
        #expect(requests.count == 1)
    }

    @Test func aRejectedRefreshTokenSignsTheUserOut() async throws {
        let (store, storage) = tokenStore(
            [signIn("octocat", expiresIn: 60, now: now), signIn("monalisa", now: now)],
            session: stub { _ in .init(body: errorJSON("bad_refresh_token")) }
        )

        await #expect(throws: GitHubError.signedOut) { try await store.accessToken(for: "octocat") }
        #expect(storage.all().map(\.login) == ["monalisa"])
        var signOuts = store.signOuts.makeAsyncIterator()
        #expect(await signOuts.next() == "octocat")
    }

    @Test func theStoreKeepsTheSignInWhenARefreshRequestFails() async throws {
        let (store, storage) = tokenStore([signIn("octocat", expiresIn: 60, now: now)], session: stub { _ in .init(status: 502) })

        await #expect(throws: GitHubError.http(status: 502, message: "")) { try await store.accessToken(for: "octocat") }
        #expect(storage.all().map(\.token.refreshToken) == ["refresh-octocat"])
    }

    @Test func theNextRequestRetriesARefreshThatFailedWithAnErrorOtherThanBadRefreshToken() async throws {
        let answers = OSAllocatedUnfairLock(initialState: [errorJSON("unverified_user_email"), tokenJSON()])
        let (store, storage) = tokenStore(
            [signIn("octocat", expiresIn: 60, now: now)], session: stub { _ in .init(body: answers.withLock { $0.removeFirst() }) }
        )

        await #expect(throws: DeviceSignInError.self) { try await store.accessToken(for: "octocat") }
        #expect(storage.all().map(\.token.refreshToken) == ["refresh-octocat"])

        #expect(try await store.accessToken(for: "octocat") == "access-new")
    }

    @Test func anExpiredRefreshTokenSignsTheUserOutWithoutARequest() async throws {
        let (store, storage) = tokenStore([signIn("octocat", expiresIn: -60, refreshExpiresIn: -1, now: now)], session: stub { _ in .init() })

        await #expect(throws: GitHubError.signedOut) { try await store.accessToken(for: "octocat") }
        #expect(storage.all().isEmpty)
        #expect(requests.isEmpty)
    }

    @Test func aRefreshThatFinishesAfterTheUserSignedOutIsNotSaved() async throws {
        let storage = MemoryStorage([signIn("octocat", expiresIn: 60, now: now)])
        let store = TokenStore(storage: storage, session: stub { _ in
            storage.remove(login: "octocat")
            return .init(body: tokenJSON())
        }, now: { now })

        await #expect(throws: GitHubError.signedOut) { try await store.accessToken(for: "octocat") }
        #expect(storage.all().isEmpty)
    }

    @Test func aClientAsksTheStoreForATokenBeforeEveryRequest() async throws {
        let session = stub { request in
            request.path == "/login/oauth/access_token" ? .init(body: tokenJSON()) : .init(body: "{}")
        }
        let storage = MemoryStorage([signIn("octocat", now: now)])
        let client = GitHubClient(session: session, login: "octocat", tokens: TokenStore(storage: storage, session: session, now: { now }))

        _ = try await client.get("/user")
        // The stored token is now a minute from expiry, as if the hours had passed.
        storage.save(signIn("octocat", expiresIn: 60, now: now))
        _ = try await client.get("/user")

        #expect(requests.map(\.path) == ["/user", "/login/oauth/access_token", "/user"])
        #expect(requests.map(\.authorization) == ["Bearer access-octocat", nil, "Bearer access-new"])
    }

    @Test func aTokenThatGitHubRejectsIsRefreshed() async throws {
        let session = stub { request in
            if request.path == "/login/oauth/access_token" { return .init(body: tokenJSON()) }
            return request.authorization == "Bearer access-new" ? .init(body: "{}") : .init(status: 401)
        }
        let storage = MemoryStorage([signIn("octocat", now: now)])
        let client = GitHubClient(session: session, login: "octocat", tokens: TokenStore(storage: storage, session: session, now: { now }))

        await #expect(throws: GitHubError.self) { try await client.get("/user") }
        _ = try await client.get("/user")

        #expect(requests.map(\.path) == ["/user", "/login/oauth/access_token", "/user"])
        #expect(storage.all().map(\.token.refreshToken) == ["refresh-new"])
    }

    @Test func aRejectedTokenThatCannotBeRefreshedSignsTheUserOut() async throws {
        let session = stub { request in
            request.path == "/login/oauth/access_token" ? .init(body: errorJSON("bad_refresh_token")) : .init(status: 401)
        }
        let storage = MemoryStorage([signIn("octocat", now: now)])
        let client = GitHubClient(session: session, login: "octocat", tokens: TokenStore(storage: storage, session: session, now: { now }))

        await #expect(throws: GitHubError.self) { try await client.get("/user") }

        #expect(storage.all().isEmpty)
        await #expect(throws: GitHubError.signedOut) { try await client.get("/user") }
    }

    @Test func aRejectedTokenThatTheStoreAlreadyReplacedIsNotRefreshedAgain() async throws {
        let (store, storage) = tokenStore([signIn("octocat", now: now)], session: stub { _ in .init(body: tokenJSON()) })

        await store.replace(rejected: "access-old", for: "octocat")

        #expect(requests.isEmpty)
        #expect(storage.all().map(\.token.accessToken) == ["access-octocat"])
    }

    // MARK: Two processes

    @Test func aRefreshHappensOnlyWhenTheTokensStillNeedItUnderTheLock() {
        let expiring = signIn("octocat", expiresIn: 60, now: now), fresh = signIn("octocat", now: now)
        let ended = signIn("octocat", expiresIn: -60, refreshExpiresIn: -1, now: now)

        #expect(TokenStore.step(stored: expiring, rejected: nil, now: now) == .refresh(expiring))
        // The other process refreshed the tokens during the wait for the lock.
        #expect(TokenStore.step(stored: fresh, rejected: nil, now: now) == .use("access-octocat"))
        #expect(TokenStore.step(stored: fresh, rejected: "access-old", now: now) == .use("access-octocat"))
        // GitHub rejected the stored token before it expired.
        #expect(TokenStore.step(stored: fresh, rejected: "access-octocat", now: now) == .refresh(fresh))
        #expect(TokenStore.step(stored: ended, rejected: nil, now: now) == .expired(ended))
        #expect(TokenStore.step(stored: nil, rejected: nil, now: now) == .signedOut)
    }

    @Test func twoStoresThatShareALockSendTheRefreshTokenOnce() async throws {
        let session = stub { _ in
            Thread.sleep(forTimeInterval: 0.05)
            return .init(body: tokenJSON())
        }
        let storage = MemoryStorage([signIn("octocat", expiresIn: 60, now: now)])
        let lock = FileLock(url: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).lock"))
        defer { try? FileManager.default.removeItem(at: lock.url) }
        let app = TokenStore(storage: storage, session: session, lock: lock, now: { now })
        let notifications = TokenStore(storage: storage, session: session, lock: lock, now: { now })

        async let first = app.accessToken(for: "octocat")
        async let second = notifications.accessToken(for: "octocat")

        #expect(try await [first, second] == ["access-new", "access-new"])
        #expect(requests.count == 1)
    }

    @Test func aSignInFromAnEarlierVersionDecodesWithoutAUserID() throws {
        let stored = #"{"login": "octocat", "avatarURL": "https://example.com/octocat.png", "token": {"accessToken": "a", "accessTokenExpiresAt": 0, "refreshToken": "r", "refreshTokenExpiresAt": 0}}"#

        #expect(try JSONDecoder().decode(SignIn.self, from: Data(stored.utf8)).userID == nil)
    }

    @Test func aMissingUserIDIsLoadedAndSaved() async throws {
        let (store, storage) = tokenStore(
            [signIn("octocat", userID: nil, now: now), signIn("monalisa", userID: 2, now: now)],
            session: stub { _ in
                .init(body: #"{"id": 583231, "login": "octocat", "avatar_url": "https://example.com/octocat.png", "html_url": "https://github.com/octocat"}"#)
            }
        )

        await store.addMissingUserIDs()

        #expect(Set(storage.all().map(\.userID)) == [583231, 2])
        #expect(requests.map(\.path) == ["/user"])
    }

    @Test func aRejectedRequestForACodeFailsWithGitHubsDescription() async {
        let session = stub { _ in .init(body: errorJSON("device_flow_disabled")) }

        await #expect(throws: DeviceSignInError.rejected(code: "device_flow_disabled", description: "About device_flow_disabled.")) {
            try await DeviceSignIn.requestCode(session: session)
        }
    }
}
