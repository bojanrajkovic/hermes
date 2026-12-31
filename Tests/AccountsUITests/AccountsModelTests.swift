import Foundation
import GitHubKit
import os
import Testing
import TestSupport
@testable import AccountsUI

/// A storage whose reads fail, as a Keychain read can.
private struct UnreadableStorage: SignInStorage {
    func all() throws -> [SignIn] { throw CocoaError(.fileReadUnknown) }
    func save(_ signIn: SignIn) {}
    func remove(login: String) {}
}

/// A storage whose first read fails, as when iOS starts the app before the user first unlocks the device.
private struct LockedStorage: SignInStorage {
    let isUnlocked = OSAllocatedUnfairLock(initialState: false)
    func all() throws -> [SignIn] {
        guard isUnlocked.withLock({ $0 }) else { throw CocoaError(.fileReadUnknown) }
        return [signIn("monalisa"), signIn("octocat")]
    }
    func save(_ signIn: SignIn) {}
    func remove(login: String) {}
}

/// Stubs GitHub's responses to a device sign-in, as if the user has already approved the code.
/// The first profile request returns `firstProfileStatus`, and later ones return 200.
private final class SignInProtocol: URLProtocol {
    static let state = OSAllocatedUnfairLock(initialState: (firstProfileStatus: 200, paths: [String]()))

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url!.path
        let status = Self.state.withLock { state in
            defer { state.paths.append(path) }
            return path == "/user" && !state.paths.contains(path) ? state.firstProfileStatus : 200
        }
        let body = switch path {
        case "/login/device/code":
            #"{"device_code": "d", "user_code": "WDJB-MJHT", "verification_uri": "https://github.com/login/device", "expires_in": 900, "interval": 0}"#
        case "/login/oauth/access_token":
            #"{"access_token": "a", "expires_in": 28800, "refresh_token": "r", "refresh_token_expires_in": 15897600}"#
        default:
            #"{"id": 583231, "login": "octocat", "name": null, "avatar_url": "https://example.com/octocat.png", "html_url": "https://github.com/octocat"}"#
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) @MainActor struct AccountsModelTests {
    /// A `UserDefaults` suite that only this test uses.
    private let defaults = UserDefaults(suiteName: "AccountsModelTests-\(UUID().uuidString)")!

    private func model(_ signIns: [SignIn]) -> AccountsModel {
        AccountsModel(storage: MemoryStorage(signIns), defaults: defaults)
    }

    @Test func nobodyIsShownWhileNobodyIsSignedIn() {
        let model = model([])

        #expect(model.current == nil)
        #expect(model.client == nil)
    }

    @Test func theFirstUserIsShownUntilAnotherIsPicked() {
        let model = model([signIn("octocat"), signIn("monalisa")])
        #expect(model.signIns.map(\.login) == ["monalisa", "octocat"])
        #expect(model.currentLogin == "monalisa")

        model.show("octocat")

        #expect(model.currentLogin == "octocat")
        #expect(model.client != nil)
    }

    @Test func thePickedUserIsShownAgainAtTheNextLaunch() {
        let signIns = [signIn("monalisa"), signIn("octocat")]
        model(signIns).show("octocat")

        #expect(model(signIns).currentLogin == "octocat")
    }

    @Test func theFirstUserIsShownWhenTheStoredUserIsNoLongerSignedIn() {
        model([signIn("monalisa"), signIn("octocat")]).show("octocat")

        #expect(model([signIn("monalisa")]).currentLogin == "monalisa")
    }

    @Test func aFailedReadOfTheSignInsLeavesTheStoredUserUnchanged() {
        let signIns = [signIn("monalisa"), signIn("octocat")]
        model(signIns).show("octocat")

        let unreadable = AccountsModel(storage: UnreadableStorage(), defaults: defaults)

        #expect(unreadable.current == nil)
        #expect(model(signIns).currentLogin == "octocat")
    }

    @Test func theStoredUserIsShownOnceTheSignInsCanBeRead() async {
        model([signIn("monalisa"), signIn("octocat")]).show("octocat")
        let storage = LockedStorage()
        let model = AccountsModel(storage: storage, defaults: defaults)
        #expect(model.currentLogin == nil)

        storage.isUnlocked.withLock { $0 = true }
        await model.refreshCurrent()

        #expect(model.currentLogin == "octocat")
    }

    @Test func signingOutTheCurrentUserShowsTheNextUser() async {
        let model = model([signIn("monalisa"), signIn("octocat")])
        var signedOut: [String] = []
        model.onSignOut = { signedOut.append($0) }

        await model.signOut("monalisa")
        #expect(model.signIns.map(\.login) == ["octocat"])
        #expect(model.currentLogin == "octocat")

        await model.signOut("octocat")
        #expect(model.current == nil)
        #expect(model.client == nil)
        #expect(signedOut == ["monalisa", "octocat"])
    }

    @Test func aUserWhoseRefreshTokenExpiredIsRemovedFromTheList() async throws {
        let model = model([signIn("monalisa", expiresIn: -60, refreshExpiresIn: -1), signIn("octocat")])
        model.onSignOut = { _ in Issue.record("onSignOut ran after GitHub ended the sign-in") }

        await model.refreshCurrent()
        // The store reports the sign-out on a stream, which the model reads in its own task.
        for _ in 0..<1000 where model.signIns.count == 2 { try await Task.sleep(for: .milliseconds(1)) }

        #expect(model.signIns.map(\.login) == ["octocat"])
        #expect(model.currentLogin == "octocat")
    }

    /// Try Again requests another code only after GitHub rejects the approved tokens.
    @Test(arguments: [(500, 1), (401, 2)])
    func tryAgainAfterAFailedProfileRequest(status: Int, codeRequests: Int) async throws {
        SignInProtocol.state.withLock { $0 = (status, []) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SignInProtocol.self]
        let model = AccountsModel(storage: MemoryStorage(), session: URLSession(configuration: configuration), defaults: defaults)
        func finishAttempt() async throws {
            for _ in 0..<2000 {
                switch model.attempt {
                case nil, .failed: return
                default: try await Task.sleep(for: .milliseconds(1))
                }
            }
        }

        model.startSignIn()
        try await finishAttempt()
        guard case .failed = model.attempt else { Issue.record("The profile request should fail."); return }

        model.startSignIn()
        try await finishAttempt()

        #expect(model.currentLogin == "octocat")
        #expect(SignInProtocol.state.withLock(\.paths).count { $0 == "/login/device/code" } == codeRequests)
    }
}
